# AI Image Edit Agent — Backend README

This repository contains the backend for an AI image editing agent built with AWS Lambda and Amazon Bedrock. The backend provides both synchronous and asynchronous image editing flows, supports inpainting with masks, records an edit history in S3, and can optionally summarize visible changes using an LLM.

Core components

- **Amazon Bedrock** — image models for variation/inpainting and an optional LLM for summarization (nova-lite).
- **AWS Lambda** (two functions):
  - `lambda_main.py` — API entrypoint (upload, sync edit, async edit enqueue, manifest/rollback).
  - `lambda_worker.py` — SQS-triggered worker that performs queued edits (invokes Bedrock, writes results to S3, updates manifest).
- **Amazon S3** — stores originals, masks, generated edits, and a per-image `manifest.json` that tracks history and current pointer.
- **Amazon SQS** — used for async edits (prefer FIFO queues so edits for one image are processed serially).
- **Amazon API Gateway + Cognito** — HTTP API front and JWT authorizer for client requests (Lambda reads `requestContext.authorizer.jwt.claims`).

### AWS architecture diagram

Below is the system architecture diagram illustrating how the frontend, Cognito, API Gateway, Lambda (main), SQS, Lambda (worker), Bedrock, and S3 interact.

![AWS architecture diagram](/static/aws-arch.png)

Region

This code is written to assume Bedrock and related resources operate in `us-east-1` by default; the environment variables can override this.

## Architecture

Flow highlights:

- Upload: client uploads an `original` and/or a `mask` via the `/upload` endpoint. Files are stored under `images/{image_id}/...` and a `manifest.json` is created/updated.
- Synchronous edit (`/images/edit`, without `async: true`): Lambda reads the current image (manifest.current_key or original), optionally reads/accepts a mask (inline or S3 key), calls Bedrock to produce an edited image, stores the result at `images/{image_id}/edits/step-XXXX.png`, updates `manifest.json` (current_step/current_key and history), and optionally uses an LLM to summarize visible changes.
- Asynchronous edit (`/images/edit` with `async: true`): Lambda validates input, writes an inline mask to S3 if provided, then enqueues a small job message to SQS (no base64 payloads). The SQS worker (triggered by messages) runs the Bedrock call and updates S3/manifest.
- Rollback (`/images/rollback`): Copy a previous step (or original when to_step=0) to the next step index and update the manifest pointer.

S3 layout (concrete)

- images/{image_id}/manifest.json — JSON manifest (schema described below)
- images/{image_id}/{original_filename} — uploaded original image(s). First uploaded original populates `original_key` in manifest.
- images/{image_id}/masks/{mask_filename} — uploaded masks (can be referenced by key or sent inline and saved)
- images/{image_id}/edits/step-0001.png — generated edits (step numbers are 4 digits)

Manifest (example schema)

```json
{
  "image_id": "abc123",
  "created_at": "2025-10-22T...Z",
  "current_step": 2,
  "current_key": "images/abc123/edits/step-0002.png",
  "original_key": "images/abc123/original.png",
  "history": [
    {"step":1, "key":"images/abc123/edits/step-0001.png", "versionId":"...", "model":"...", "instruction":"...", "source_key":"...", "mask_key":"...", "timestamp":"..."},
    {"step":2, "key":"images/abc123/edits/step-0002.png", ...}
  ]
}
```

---

## API (HTTP) — Endpoints exposed by the API Gateway → `lambda_main.lambda_handler`

Notes: Lambda reads JWT claims at `event.requestContext.authorizer.jwt.claims` and uses `sub` as `user_sub` for metadata. All bodies are JSON. Responses are JSON with a top-level `ok` when successful.

1. POST /upload

Purpose: Upload an original image and/or a mask for an `image_id`. This creates/ensures the manifest.

Body (JSON):

- image_id: string (required)
- instruction: string (optional, saved to metadata)
- original: { content_base64: string, content_type?: string, filename?: string } (optional)
- mask: { content_base64: string, content_type?: string, filename?: string, kind?: string, width?: int, height?: int } (optional)

Responses

- 200: { ok: true, bucket, image_id, manifest_key, manifest_version, stored: { original?, mask? } }
- 400/403/404: { error: ... }

2. POST /images/edit

Purpose: Create an edit from the manifest current image (or original) using an instruction. Two modes:

- sync (default): Lambda calls Bedrock during the request and returns a presigned URL to the new edit.
- async: set `async: true` in the body. Lambda enqueues an SQS message (no base64 payload) and returns a `job_id` (202 Accepted).

Body (JSON):

- image_id: string (required)
- instruction: string (required)
- async: boolean (optional) — if true, enqueue to SQS
- model: string (optional) — model id for Bedrock (default from env)
- options: object (optional) — passed through to the Bedrock invocation (supports cfgScale, seed)
- mask_key: string (optional) — existing S3 mask key under the same image namespace
- mask: { content_base64: string, ... } (optional) — inline mask; when provided it will be saved to S3 and used

Sync response (200):

```json
{
  "ok": true,
  "bucket": "...",
  "image_id": "...",
  "step": 2,
  "edit_key": "images/.../edits/step-0002.png",
  "edit_version": "...",
  "manifest_key": "...",
  "manifest_version": "...",
  "url": "<presigned GET>",
  "mask_used": false,
  "mask_key": "",
  "summary": "..."
}
```

Async response (202):

```json
{ "ok": true, "mode": "async", "job_id": "..." }
```

Message format for SQS (what the API enqueues in async mode)

```json
{
  "job_id": "uuid",
  "user_sub": "...",
  "image_id": "...",
  "instruction": "...",
  "model": "...",
  "options": {...},
  "source_key": "images/{image_id}/...",
  "mask_key": "images/{image_id}/masks/..."
}
```

The worker reads this message, performs the Bedrock call, writes the edit to `edits/step-XXXX.png`, and updates the manifest.

3. POST /images/rollback

Purpose: Rollback (branch) by copying a previous step or the original into the next step index and pointing current to it.

Body (JSON): { image_id: string, to_step: int }

Behavior:

- to_step = 0: copy `original_key` → `edits/step-0001.png`.
- otherwise: find history entry with step == to_step, copy that key → `edits/step-(to_step+1)`, and set current_step to to_step+1.

Response (200):

```json
{
  "ok": true,
  "image_id": "...",
  "copied_from_step": 1,
  "current_step": 2,
  "current_key": "...",
  "edit_version": "...",
  "manifest_key": "...",
  "manifest_version": "...",
  "url": "..."
}
```

4. GET /images/manifest

Purpose: Retrieve the manifest and a presigned URL for the current image.

Query parameters: `image_id` (required)

Response (200): { ok: true, image_id, current_step, current_key, url, manifest_key }

---

## Environment variables

- BUCKET (required) — S3 bucket used for all artifacts
- QUEUE_URL — SQS queue URL for async jobs (FIFO recommended)
- BEDROCK_REGION — default: us-east-1
- DEFAULT_MODEL — default image model id (e.g. amazon.titan-image-generator-v2:0)
- LLM_MODEL — model used for summarization (optional, default amazon.nova-lite-v1:0)
- DRY_RUN — when set to "1", sync edit will copy source → edits/step... (no Bedrock calls) useful for local testing

## Permissions (IAM) — minimal needs for Lambdas

- S3: GetObject, PutObject, CopyObject, HeadObject, GetObjectVersion (on BUCKET/images/\*)
- SQS: SendMessage (for API lambda), ReceiveMessage/DeleteMessage/ChangeMessageVisibility (for worker role)
- Bedrock: InvokeModel, Converse (as used in the code)

## Examples

Upload original (body omitted; send base64-encoded image in `original.content_base64`). The first uploaded original sets `original_key` in manifest.

Sync edit example (pseudobody):

```json
{
  "image_id": "my-image-1",
  "instruction": "Make the sky more dramatic with deep orange tones",
  "options": { "cfgScale": 7.5, "seed": 42 }
}
```

Async edit example (with inline mask):

```json
{
  "image_id": "my-image-1",
  "instruction": "Replace the background with a beach",
  "async": true,
  "mask": { "content_base64": "...", "filename": "bg-mask.png" }
}
```

Rollback example:

POST /images/rollback

```json
{
  "image_id": "my-image-1",
  "to_step": 1
}
```

---
