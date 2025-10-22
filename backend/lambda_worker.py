# ---- image-edit-worker (SQS trigger) ----
import os, json, base64, datetime, traceback
import boto3
from botocore.exceptions import ClientError, EndpointConnectionError, ReadTimeoutError

# ---------- ENV ----------
BUCKET = os.environ["BUCKET"]
BEDROCK_REGION = os.environ.get("BEDROCK_REGION", "us-east-1")
DEFAULT_MODEL  = os.environ.get("DEFAULT_MODEL",  "amazon.titan-image-generator-v2:0")

# ---------- CLIENTS ----------
s3 = boto3.client("s3")
bedrock = boto3.client("bedrock-runtime", region_name=BEDROCK_REGION)

# ---------- utils ----------
def _json(x): return json.dumps(x, ensure_ascii=False)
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

def _get_obj_bytes(key: str) -> bytes:
    obj = s3.get_object(Bucket=BUCKET, Key=key)
    return obj["Body"].read()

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

    print(f"[BRK] worker invoke model={model_id} region={BEDROCK_REGION} "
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

    body = json.loads(data)
    images = body.get("images") or []
    if not images:
        snippet = (data[:400].decode("utf-8", "ignore") if isinstance(data, (bytes, bytearray)) else str(data)[:400])
        raise RuntimeError(f"no images in response: {snippet}")
    first = images[0]
    out_b64 = first["bytes"] if isinstance(first, dict) and "bytes" in first else first
    return base64.b64decode(out_b64)

# ---------- SQS handler ----------
def lambda_handler(event, context):
    # 批处理：逐条处理；若抛异常，Lambda 不会删除消息，SQS 会重试/进DLQ
    for rec in event.get("Records", []):
        msg_raw = rec.get("body") or "{}"
        print("[SQS] got:", msg_raw[:800])
        msg = json.loads(msg_raw)
        _process_one(msg)

def _process_one(msg: dict):
    # 取参数
    image_id   = (msg.get("image_id") or "").strip()
    instruction= (msg.get("instruction") or "").strip()
    model      = msg.get("model", DEFAULT_MODEL)
    options    = msg.get("options", {})
    source_key = (msg.get("source_key") or "").strip()
    mask_key   = (msg.get("mask_key") or "").strip()
    user_sub   = msg.get("user_sub", "unknown")

    if not image_id or not instruction or not source_key:
        raise ValueError("invalid message: missing image_id/instruction/source_key")

    # 读源图/掩膜
    src_bytes = _get_obj_bytes(source_key)
    mask_bytes = _get_obj_bytes(mask_key) if mask_key else None

    # 计算下一步 & 目标 key（与你的同步逻辑一致）
    manifest, manifest_key, _ = _ensure_manifest(image_id)
    next_step = int(manifest.get("current_step", 0)) + 1
    edit_key  = f"images/{image_id}/edits/step-{next_step:04d}.png"

    # 调 Bedrock
    edited_png = _invoke_titan_edit(src_bytes, instruction, mask_bytes, options, model_id=model)

    # 落 S3
    put = s3.put_object(
        Bucket=BUCKET, Key=edit_key, Body=edited_png, ContentType="image/png",
        Metadata={
            "type":"edit","user_sub":user_sub,"instruction":instruction[:200],
            "model":model,"bedrock_region":BEDROCK_REGION,
            "mask_used": str(bool(mask_bytes)).lower(), "mask_key": mask_key
        }
    )
    version_id = put.get("VersionId")

    # 更新 manifest
    manifest["current_step"] = next_step
    manifest["current_key"]  = edit_key
    manifest.setdefault("history", []).append({
        "step": next_step, "key": edit_key, "versionId": version_id or "",
        "model": model, "instruction": instruction,
        "source_key": source_key, "mask_key": mask_key, "options": options,
        "user_sub": user_sub, "timestamp": _nowz(), "mask_used": bool(mask_bytes)
    })
    _save_manifest(manifest_key, manifest)

    # 日志给个预签名地址（便于排查）
    url = s3.generate_presigned_url("get_object", Params={"Bucket": BUCKET, "Key": edit_key}, ExpiresIn=900)
    print(f"[SQS] DONE image_id={image_id} step={next_step} key={edit_key} url={url}")
