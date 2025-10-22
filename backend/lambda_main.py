import os, json, base64, datetime, traceback
from urllib.parse import unquote
import boto3
from botocore.exceptions import ClientError
import uuid


# ---------- ENV ----------
BUCKET = os.environ["BUCKET"]
BEDROCK_REGION = os.environ.get("BEDROCK_REGION", "us-east-1")
DEFAULT_MODEL  = os.environ.get("DEFAULT_MODEL",  "amazon.titan-image-generator-v2:0")
QUEUE_URL = os.environ.get("QUEUE_URL", "https://sqs.us-east-1.amazonaws.com/440744250720/image-edits.fifo")
LLM_ENABLED = "1"
# LLM_MODEL   = os.environ.get("LLM_MODEL", "anthropic.claude-3-5-sonnet-20240620-v1:0")
LLM_MODEL = os.environ.get("LLM_MODEL", "amazon.nova-lite-v1:0")
LLM_LANG    = os.environ.get("LLM_LANG", "en")  # "zh" or "en"

# ---------- CLIENTS ----------
s3 = boto3.client("s3")
bedrock = boto3.client("bedrock-runtime", region_name=BEDROCK_REGION)
sqs = boto3.client("sqs", region_name=BEDROCK_REGION)

# ---------- utils ----------
def _json(x): return json.dumps(x, ensure_ascii=False)
def _b64(s):  return base64.b64decode(s, validate=True)
def _b64enc(b): return base64.b64encode(b).decode("utf-8")
def _nowz():  return datetime.datetime.utcnow().isoformat(timespec="seconds") + "Z"

def _ensure_manifest(image_id: str):
    key = f"images/{image_id}/manifest.json"
    try:
        obj = s3.get_object(Bucket=BUCKET, Key=key)
        data = json.loads(obj["Body"].read().decode("utf-8"))
        return data, key, obj.get("VersionId")
    except ClientError as e:
        code = e.response.get("Error", {}).get("Code", "")
        if code in ("NoSuchKey", "404", "AccessDenied", "403"):
            data = {"image_id": image_id, "current_step": 0, "current_key": "", "history": [], "created_at": _nowz()}
            put = s3.put_object(Bucket=BUCKET, Key=key, Body=_json(data).encode("utf-8"),
                                ContentType="application/json; charset=utf-8")
            return data, key, put.get("VersionId")
        raise

def _save_manifest(key: str, manifest: dict):
    put = s3.put_object(Bucket=BUCKET, Key=key,
                        Body=_json(manifest).encode("utf-8"),
                        ContentType="application/json; charset=utf-8")
    return put.get("VersionId")

def _b64(b: bytes) -> str:
    # Bedrock Converse 期望 base64-encoded string
    return base64.b64encode(b).decode("utf-8") if b else ""


def _ext_from_key(k: str):
    k = k.lower()
    for ext in (".png", ".jpg", ".jpeg", ".webp"):
        if k.endswith(ext): return ext
    return ".png"

def _get_obj_bytes(key: str) -> bytes:
    obj = s3.get_object(Bucket=BUCKET, Key=key)
    return obj["Body"].read()
    
from botocore.exceptions import ClientError, EndpointConnectionError, ReadTimeoutError

def _invoke_titan_edit(image_bytes: bytes, instruction: str, mask_bytes: bytes|None, opts: dict, model_id: str|None=None) -> bytes:
    model_id = model_id or DEFAULT_MODEL

    img_b64 = base64.b64encode(image_bytes).decode("utf-8")

    image_generation_config = {}
    if "cfgScale" in opts: image_generation_config["cfgScale"] = float(opts["cfgScale"])
    if "seed" in opts:     image_generation_config["seed"] = int(opts["seed"])

    if mask_bytes:
        payload = {
            "taskType": "INPAINTING",
            "inPaintingParams": {
                "image": img_b64,
                "text": instruction,
                "maskImage": base64.b64encode(mask_bytes).decode("utf-8")
            },
            "imageGenerationConfig": image_generation_config
        }
    else:
        payload = {
            "taskType": "IMAGE_VARIATION",
            "imageVariationParams": {
                "images": [img_b64],
                "text": instruction
            },
            "imageGenerationConfig": image_generation_config
        }

    print(f"[BRK] before invoke model={model_id} region={BEDROCK_REGION} "
          f"task={payload['taskType']} cfg={image_generation_config} "
          f"img_len={len(img_b64)} has_mask={bool(mask_bytes)}")

    try:
        resp = bedrock.invoke_model(modelId=model_id, body=json.dumps(payload).encode("utf-8"))
    except EndpointConnectionError as e:
        print("[BRK] EndpointConnectionError:", repr(e))
        raise RuntimeError("cannot reach Bedrock endpoint (check VPC/NAT/VPC Endpoint and region)")
    except ReadTimeoutError as e:
        print("[BRK] ReadTimeoutError:", repr(e))
        raise RuntimeError("bedrock runtime timed out (increase Lambda timeout / reduce payload)")
    except ClientError as e:
        er = e.response or {}
        print("[BRK] ClientError:", json.dumps(er, ensure_ascii=False)[:1200])
        msg = er.get("Error", {}).get("Message") or str(e)
        raise RuntimeError(f"bedrock client error: {msg}")
    except Exception as e:
        print("[BRK] UnknownError:", repr(e))
        raise

    raw = resp.get("body")
    data = raw.read() if hasattr(raw, "read") else raw
    snippet = (data[:400].decode("utf-8", "ignore") if isinstance(data, (bytes, bytearray)) else str(data)[:400])
    print("[BRK] after invoke, body snippet:", snippet)

    try:
        body = json.loads(data)
        images = body.get("images") or []
        if not images:
            raise RuntimeError(f"no images in response: {snippet}")
        first = images[0]
        out_b64 = first["bytes"] if isinstance(first, dict) and "bytes" in first else first
        return base64.b64decode(out_b64)
    except Exception as e:
        print("[BRK] parse/decode error:", repr(e))
        raise RuntimeError(f"parse bedrock response failed: {snippet}")

def _summarize_edit_with_llm(src_png: bytes, out_png: bytes, instruction: str) -> str:
    if not LLM_ENABLED:
        return ""

    # 放到 system 更规范
    sys_prompt_en = (
        "You are an image-edit reviewer. Given the user instruction, the BEFORE image and the AFTER image, "
        "summarize in 1–3 bullet points what visibly changed (style/color/composition/added or removed elements). "
        "Be concise and avoid speculation."
    )

    user_content = [{"text": f"Instruction: {instruction}"}]

    # 仅在存在时附上图片（Nova Lite 支持 image blocks）
    if src_png:
        user_content.append({
            "image": {
                "format": "png",
                "source": {"bytes": src_png}  # 使用 SDK，raw bytes 即可
            }
        })
    if out_png:
        user_content.append({
            "image": {
                "format": "png",
                "source": {"bytes": out_png}
            }
        })

    # 若两张图都没有，降级为仅文本（避免模型等待图像）
    if len(user_content) == 1:
        user_content.insert(0, {"text": "Images unavailable; summarize based on the instruction only."})

    try:
        resp = bedrock.converse(
            modelId=LLM_MODEL,
            system=[{"text": sys_prompt_en}],
            messages=[{"role": "user", "content": user_content}],
            inferenceConfig={
                "maxTokens": 256,
                "temperature": 0.2,
                "topP": 0.9
            }
        )
        msg = (resp.get("output") or {}).get("message") or {}
        parts = msg.get("content") or []
        texts = [p.get("text") for p in parts if p.get("text")]
        return ("\n".join(texts)).strip()[:2000]
    except Exception as e:
        print("[LLM] summarize failed:", repr(e))
        return ""


# ---------- upload ----------
def handle_upload(body, user_sub):
    image_id = body.get("image_id")
    if not image_id:
        return 400, {"error": "image_id required"}

    instruction = body.get("instruction", "")
    original = body.get("original")
    mask = body.get("mask")
    if not original and not mask:
        return 400, {"error": "either 'original' or 'mask' required"}

    manifest, manifest_key, manifest_ver = _ensure_manifest(image_id)
    stored = {}

    if original:
        try:
            o_blob = _b64(original["content_base64"])
        except Exception:
            return 400, {"error": "invalid original.content_base64"}
        o_name = original.get("filename", "original.png")
        o_ct   = original.get("content_type", "image/png")
        o_key  = f"images/{image_id}/{o_name}"
        put = s3.put_object(Bucket=BUCKET, Key=o_key, Body=o_blob, ContentType=o_ct, Metadata={
            "type": "original", "user_sub": user_sub, "instruction": instruction[:200]
        })
        stored["original"] = {"key": o_key, "version_id": put.get("VersionId"), "content_type": o_ct, "filename": o_name}
        
        if not manifest.get("original_key"):
            manifest["original_key"] = o_key
            _save_manifest(manifest_key, manifest)
    if mask:
        try:
            m_blob = _b64(mask["content_base64"])
        except Exception:
            return 400, {"error": "invalid mask.content_base64"}
        m_name = mask.get("filename", "m1.png")
        m_ct   = mask.get("content_type", "image/png")
        m_kind = mask.get("kind", "binary")
        m_width = mask.get("width", "")
        m_height = mask.get("height", "")
        m_key  = f"images/{image_id}/masks/{m_name}"
        put = s3.put_object(Bucket=BUCKET, Key=m_key, Body=m_blob, ContentType=m_ct, Metadata={
            "type": "mask", "kind": str(m_kind), "width": str(m_width), "height": str(m_height),
            "user_sub": user_sub, "instruction": instruction[:200]
        })
        stored["mask"] = {"key": m_key, "version_id": put.get("VersionId"), "content_type": m_ct,
                          "filename": m_name, "kind": m_kind, "width": m_width, "height": m_height}

    payload = {
        "ok": True,
        "bucket": BUCKET,
        "image_id": image_id,
        "instruction": instruction,
        "manifest_key": manifest_key,
        "manifest_version": manifest_ver,
        "stored": stored
    }
    return 200, payload


# ---------- get ---------- 
def handle_manifest_get(event):
    params = event.get("queryStringParameters") or {}
    image_id = (params.get("image_id") or "").strip()
    if not image_id:
        return 400, {"error": "image_id required"}

    manifest, manifest_key, _ = _ensure_manifest(image_id)
    current_key = manifest.get("current_key") or ""
    url = ""
    if current_key:
        url = s3.generate_presigned_url(
            "get_object",
            Params={"Bucket": BUCKET, "Key": current_key},
            ExpiresIn=900  # 15 min
        )
    payload = {
        "ok": True,
        "image_id": image_id,
        "current_step": int(manifest.get("current_step", 0)),
        "current_key": current_key,
        "url": url,                 # 给到前端直接 <img src=url>
        "manifest_key": manifest_key
    }
    return 200, payload

# ---------- edit (with Bedrock, add support to mask) ----------
def handle_edit(body, user_sub):
    """
    根据 manifest 的 current_key / original_key 选择输入，不要求 source_key。
    传入：
      - image_id (required)
      - instruction (required)
      - (可选) model / options
      - (可选) mask_key  —— 使用已存在的 S3 掩膜
      - (可选) mask      —— 直接上传本次掩膜 {content_base64, content_type, filename, kind, width, height}
    """
    if body.get("async") is True:
            image_id    = (body.get("image_id") or "").strip()
            instruction = (body.get("instruction") or "").strip()
            if not image_id:    return 400, {"error": "image_id required"}
            if not instruction: return 400, {"error": "instruction required"}
    
            # 读 manifest，确定 source_key（与你现有逻辑一致）
            manifest, _, _ = _ensure_manifest(image_id)
            source_key = manifest.get("current_key") or manifest.get("original_key")
            if not source_key:
                return 400, {"error":"no source image yet: upload an original first"}
            if not source_key.startswith(f"images/{image_id}/"):
                return 400, {"error":"manifest source_key outside namespace", "source_key": source_key}
    
            # 处理 mask：若本次带 base64，先落 S3；否则接受 mask_key
            mask_key = (body.get("mask_key") or "").strip()
            mask_obj = body.get("mask")
            if mask_obj:
                try:
                    m_blob = _b64(mask_obj["content_base64"])
                except Exception:
                    return 400, {"error":"invalid mask.content_base64"}
                m_name = mask_obj.get("filename", f"m-{_nowz().replace(':','').replace('-','')}.png")
                m_ct   = mask_obj.get("content_type", "image/png")
                mk     = f"images/{image_id}/masks/{m_name}"
                s3.put_object(Bucket=BUCKET, Key=mk, Body=m_blob, ContentType=m_ct, Metadata={
                    "type":"mask","user_sub":user_sub,"instruction":instruction[:200]
                })
                mask_key = mk
            elif mask_key and not mask_key.startswith(f"images/{image_id}/"):
                return 400, {"error":"mask_key outside namespace", "mask_key": mask_key}
    
            # 组装“瘦”消息（不要塞 base64）
            job_id = str(uuid.uuid4())
            msg = {
                "job_id": job_id,
                "user_sub": user_sub,
                "image_id": image_id,
                "instruction": instruction,
                "model": body.get("model", DEFAULT_MODEL),
                "options": body.get("options", {}),
                "source_key": source_key,
                "mask_key": mask_key
            }
    
            # 发送到 SQS（FIFO / 标准两种都兼容）
            params = {
                "QueueUrl": QUEUE_URL,
                "MessageBody": _json(msg),
            }
            if QUEUE_URL.endswith(".fifo"):
                params["MessageGroupId"] = image_id              # 必填：同一图片串行
                params["MessageDeduplicationId"] = job_id        # 建议总是带上，去重更可控
            sqs.send_message(**params)
    
            return 202, {"ok": True, "mode": "async", "job_id": job_id}
        
    image_id = (body.get("image_id") or "").strip()
    if not image_id:
        return 400, {"error": "image_id required"}

    instruction = (body.get("instruction") or "").strip()
    if not instruction:
        return 400, {"error": "instruction required"}

    model   = body.get("model", DEFAULT_MODEL)
    options = body.get("options", {})

    # 读取/初始化 manifest
    manifest, manifest_key, _ = _ensure_manifest(image_id)
    current_step = int(manifest.get("current_step", 0))
    next_step    = current_step + 1

    # 选择输入图：current_key 优先，否则 original_key
    source_key = manifest.get("current_key") or manifest.get("original_key")
    if not source_key:
        return 400, {"error": "no source image yet: upload an original first"}
    if not source_key.startswith(f"images/{image_id}/"):
        return 400, {"error": "manifest source_key outside namespace", "source_key": source_key}

    # 读取源图
    try:
        src_obj   = s3.get_object(Bucket=BUCKET, Key=source_key)
        src_bytes = src_obj["Body"].read()
        print(f"EDIT(manifest) image_id={image_id} use={source_key} bytes={len(src_bytes)} step={next_step}")
    except ClientError as e:
        code = e.response.get("Error", {}).get("Code", "")
        if code in ("NoSuchKey","404"): return 404, {"error":"source not found", "key":source_key}
        if code in ("AccessDenied","403"): return 403, {"error":"access denied on source", "key":source_key}
        raise

    # ---- 解析掩膜（两种输入：mask 或 mask_key）----
    mask_key_in  = (body.get("mask_key") or "").strip()
    mask_obj_in  = body.get("mask")
    mask_bytes   = None
    resolved_mask_key = ""

    # 情况 1：inline 掩膜（会保存到 S3 再使用）
    if mask_obj_in:
        try:
            m_blob = _b64(mask_obj_in["content_base64"])
        except Exception:
            return 400, {"error": "invalid mask.content_base64"}
        m_name   = mask_obj_in.get("filename", f"m-{_nowz().replace(':','').replace('-','')}.png")
        m_ct     = mask_obj_in.get("content_type", "image/png")
        m_kind   = str(mask_obj_in.get("kind", "binary"))
        m_width  = str(mask_obj_in.get("width", ""))
        m_height = str(mask_obj_in.get("height", ""))
        resolved_mask_key = f"images/{image_id}/masks/{m_name}"

        put = s3.put_object(
            Bucket=BUCKET, Key=resolved_mask_key, Body=m_blob, ContentType=m_ct,
            Metadata={
                "type":"mask", "kind": m_kind, "width": m_width, "height": m_height,
                "user_sub": user_sub, "instruction": instruction[:200]
            }
        )
        mask_bytes = m_blob
        print(f"EDIT(mask-inline) saved mask to {resolved_mask_key} ver={put.get('VersionId')} size={len(mask_bytes)}")

    # 情况 2：复用 S3 掩膜
    elif mask_key_in:
        if not mask_key_in.startswith(f"images/{image_id}/"):
            return 400, {"error": "mask_key outside namespace", "mask_key": mask_key_in}
        try:
            mask_bytes = _get_obj_bytes(mask_key_in)
            resolved_mask_key = mask_key_in
            print(f"EDIT(mask-s3) mask_key={mask_key_in} size={len(mask_bytes)}")
        except ClientError as e:
            code = e.response.get("Error", {}).get("Code", "")
            if code in ("NoSuchKey","404"): return 404, {"error":"mask not found", "mask_key":mask_key_in}
            if code in ("AccessDenied","403"): return 403, {"error":"access denied on mask", "mask_key":mask_key_in}
            raise

    mask_used = bool(mask_bytes)

    # 目标 key
    edit_key = f"images/{image_id}/edits/step-{next_step:04d}.png"

    # DRY_RUN：不调 Bedrock，直接复制，但记录掩膜信息
    if os.environ.get("DRY_RUN") == "1":
        s3.copy_object(
            Bucket=BUCKET, Key=edit_key,
            CopySource={"Bucket": BUCKET, "Key": source_key},
            MetadataDirective="REPLACE",
            ContentType="image/png",
            Metadata={
                "type":"edit","user_sub":user_sub,"instruction":instruction[:200],
                "model":model,"bedrock_region":BEDROCK_REGION,"dry_run":"1",
                "mask_used": str(mask_used).lower(), "mask_key": resolved_mask_key
            }
        )
        head = s3.head_object(Bucket=BUCKET, Key=edit_key)
        version_id = head.get("VersionId")
    else:
        # 调用 Bedrock（有掩膜→INPAINTING，无掩膜→VARIATION）
        try:
            print(f"Bedrock invoke model={model} region={BEDROCK_REGION} opts={options} mask_used={mask_used}")
            edited_png = _invoke_titan_edit(src_bytes, instruction, mask_bytes, options, model_id=model)
            put = s3.put_object(
                Bucket=BUCKET, Key=edit_key, Body=edited_png, ContentType="image/png",
                Metadata={
                    "type":"edit","user_sub":user_sub,"instruction":instruction[:200],
                    "model":model,"bedrock_region":BEDROCK_REGION,
                    "mask_used": str(mask_used).lower(), "mask_key": resolved_mask_key
                }
            )
            version_id = put.get("VersionId")
            summary = _summarize_edit_with_llm(src_bytes, edited_png, instruction)
            
        except Exception as e:
            print("=== Bedrock failed (manifest,with-mask-support) ==="); print(repr(e))
            import traceback as tb; print(tb.format_exc())
            return 500, {"error": "bedrock call failed", "detail": str(e)}

    # 更新 manifest：步数 + 当前指向 + 记录掩膜
    manifest["current_step"] = next_step
    manifest["current_key"]  = edit_key
    manifest.setdefault("history", []).append({
            "step": next_step,
            "key": edit_key,
            "versionId": version_id or "",
            "model": model,
            "instruction": instruction,
            "source_key": source_key,
            "mask_key": resolved_mask_key,
            "options": options,
            "user_sub": user_sub,
            "timestamp": _nowz(),
            "mask_used": mask_used,
            "llm_summary": summary or ""
        })
    manifest_ver = _save_manifest(manifest_key, manifest)

    # 返回预签名 URL
    url = s3.generate_presigned_url("get_object", Params={"Bucket": BUCKET, "Key": edit_key}, ExpiresIn=900)
    return 200, {
        "ok": True, "bucket": BUCKET, "image_id": image_id, "step": next_step,
        "edit_key": edit_key, "edit_version": version_id,
        "manifest_key": manifest_key, "manifest_version": manifest_ver,
        "url": url, "mask_used": mask_used, "mask_key": resolved_mask_key,
        "summary": summary or ""
    }

def _upsert_history_step(manifest: dict, step: int, new_entry: dict):
    """将 history 中 step==N 的条目替换为 new_entry；若没有则追加。"""
    hist = manifest.setdefault("history", [])
    for i, it in enumerate(hist):
        if int(it.get("step", -1)) == step:
            hist[i] = new_entry
            return
    hist.append(new_entry)

def handle_rollback(body, user_sub):
    """
    POST /images/rollback
    Body: { "image_id": "...", "to_step": <int> }
    语义：将 step N 复制到 step N+1（覆盖现有 N+1），并把 current 指向 N+1。
    特例：to_step=0 表示从 original_key 复制到 step-0001。
    """
    image_id = (body.get("image_id") or "").strip()
    if not image_id:
        return 400, {"error": "image_id required"}

    if "to_step" not in body:
        return 400, {"error": "to_step required"}
    try:
        to_step = int(body.get("to_step"))
    except Exception:
        return 400, {"error": "to_step must be an integer"}

    # 读取 manifest
    manifest, manifest_key, _ = _ensure_manifest(image_id)
    history = manifest.get("history") or []

    # 找源 key（N==0 用 original_key；否则在 history 找 step N）
    if to_step == 0:
        src_key = manifest.get("original_key")
        if not src_key:
            return 400, {"error": "original_key not found; upload first"}
    else:
        src_key = None
        for it in history:
            if int(it.get("step", -1)) == to_step:
                src_key = it.get("key")
                break
        if not src_key:
            return 404, {"error": "to_step not found in history", "to_step": to_step}

    if not src_key.startswith(f"images/{image_id}/"):
        return 400, {"error": "source outside namespace", "key": src_key}

    # 目标为 N+1，覆盖写
    next_step = to_step + 1
    ext = _ext_from_key(src_key)
    dst_key = f"images/{image_id}/edits/step-{next_step:04d}{ext}"

    # 复制覆盖（保留/或替换 ContentType；默认按扩展名给 PNG，可按需改成 head 源取 ContentType）
    s3.copy_object(
        Bucket=BUCKET,
        Key=dst_key,
        CopySource={"Bucket": BUCKET, "Key": src_key},
        MetadataDirective="REPLACE",
        ContentType="image/png",
        Metadata={
            "type": "edit",
            "user_sub": user_sub,
            "instruction": "(rollback-copy)",
            "model": "(copy)",
            "branched_from_step": str(to_step)
        }
    )
    head = s3.head_object(Bucket=BUCKET, Key=dst_key)
    dst_ver = head.get("VersionId")

    # 更新 manifest 指针 & history（覆盖/插入 step N+1 的历史项）
    manifest["current_step"] = next_step
    manifest["current_key"]  = dst_key

    _upsert_history_step(manifest, next_step, {
        "step": next_step,
        "key": dst_key,
        "versionId": dst_ver or "",
        "model": "(copy)",
        "instruction": "(rollback-copy)",
        "source_key": src_key,
        "mask_key": "",
        "options": {},
        "user_sub": user_sub,
        "timestamp": _nowz(),
        "rollback_from_step": to_step
    })

    manifest_ver = _save_manifest(manifest_key, manifest)

    # 预签名 URL 方便前端立即预览
    url = s3.generate_presigned_url(
        "get_object", Params={"Bucket": BUCKET, "Key": dst_key}, ExpiresIn=900
    )

    return 200, {
        "ok": True,
        "image_id": image_id,
        "copied_from_step": to_step,
        "current_step": next_step,
        "current_key": dst_key,
        "edit_version": dst_ver,
        "manifest_key": manifest_key,
        "manifest_version": manifest_ver,
        "url": url
    }



# ---------- entry ----------
def lambda_handler(event, context):
    try:
        claims = event.get("requestContext", {}).get("authorizer", {}).get("jwt", {}).get("claims", {}) or {}
        user_sub = claims.get("sub", "unknown")
        http = event.get("requestContext", {}).get("http", {}) or {}
        path = http.get("path", "")
        method = http.get("method", "")
        print(f"DEBUG method={method} path={path} user={user_sub}")

        try:
            body = json.loads(event.get("body") or "{}")
        except Exception:
            return {"statusCode": 400, "body": _json({"error": "invalid json"})}

        if path.endswith("/upload"):
            status, payload = handle_upload(body, user_sub)
        elif path.endswith("/images/edit"):
            status, payload = handle_edit(body, user_sub)
        elif path.endswith("/images/rollback"):
            status, payload = handle_rollback(body, user_sub)
        elif path.endswith("/images/manifest"):
            status, payload = handle_manifest_get(event)
        else:
            return {"statusCode": 404, "body": _json({"error": "unknown route", "path": path})}

        return {"statusCode": status, "headers": {"Content-Type": "application/json"}, "body": _json(payload)}
    except Exception as e:
        print("FATAL:", repr(e)); print(traceback.format_exc())
        return {"statusCode": 500, "headers": {"Content-Type": "application/json"},
                "body": _json({"error": "internal", "detail": repr(e)})}

