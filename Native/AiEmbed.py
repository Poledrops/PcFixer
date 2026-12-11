"""PCFixer local embedding worker. Loads the model once, then answers requests until its input closes.

Each request is one UTF-8 JSON line {"texts": [...]} on standard input. Each reply is one ASCII JSON
line on standard output: {"ready": true} once the model is loaded, then {"vectors": [...]} or
{"error": "..."} per request. Library output goes to the log file so it cannot mix with the replies.

Network access is blocked before any model library is imported, so loading and inference
cannot reach the internet even if the model package asks for it.
"""
import argparse
import json
import os
import socket
import sys


def block_network():
    def refuse(*args, **kwargs):
        raise OSError("PCFixer: network access is disabled for the local model")

    socket.socket.connect = refuse
    socket.socket.connect_ex = refuse
    socket.create_connection = refuse
    socket.getaddrinfo = refuse
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"


def sentence_transformers_encoder(model_dir, device, dtype):
    from sentence_transformers import SentenceTransformer

    model = SentenceTransformer(
        model_dir,
        device=device,
        trust_remote_code=True,
        local_files_only=True,
        model_kwargs={"torch_dtype": dtype},
    )
    # Complaints and examples are compared with each other, so both sides get the same task prompt.
    prompt = "classification" if "classification" in (getattr(model, "prompts", None) or {}) else None

    def encode(texts):
        vectors = model.encode(texts, prompt_name=prompt, batch_size=1, normalize_embeddings=True, show_progress_bar=False)
        return [[float(value) for value in vector] for vector in vectors]

    return encode


def transformers_encoder(model_dir, device, dtype):
    import torch
    from transformers import AutoModel, AutoTokenizer

    tokenizer = AutoTokenizer.from_pretrained(model_dir, trust_remote_code=True, local_files_only=True)
    model = AutoModel.from_pretrained(model_dir, trust_remote_code=True, local_files_only=True, torch_dtype=dtype)
    model.to(device).eval()
    limit = min(int(getattr(model.config, "max_position_embeddings", 512) or 512), 512)

    def encode(texts):
        vectors = []
        with torch.inference_mode():
            for text in texts:
                # One text at a time: no padding, so the last token is always the last real token.
                inputs = tokenizer(text, return_tensors="pt", truncation=True, max_length=limit).to(device)
                output = model(**inputs)
                vector = getattr(output, "sentence_embedding", None)
                if vector is None:
                    vector = getattr(output, "embeddings", None)
                if vector is None:
                    # Decoder-based embedding models pool the last token.
                    vector = output.last_hidden_state[:, -1]
                vector = torch.nn.functional.normalize(vector.float().reshape(1, -1), dim=1)
                vectors.append(vector[0].cpu().tolist())
        return vectors

    return encode


def load_encoder(model_dir, requested_device):
    import torch

    device = "cuda" if requested_device == "cuda" and torch.cuda.is_available() else "cpu"
    dtype = torch.bfloat16
    model_dir = os.path.abspath(model_dir)
    if os.path.isfile(os.path.join(model_dir, "modules.json")):
        return device, sentence_transformers_encoder(model_dir, device, dtype)
    return device, transformers_encoder(model_dir, device, dtype)


def describe(error):
    # The caller shows this text to the user.
    return "%s: %s" % (type(error).__name__, error)


def serve(model_dir, requested_device, log_path):
    # Replies use a private copy of standard output. Everything else written to standard output
    # or standard error, including by native libraries, goes to the log.
    reply = os.fdopen(os.dup(1), "w", encoding="ascii", newline="\n")
    log = open(log_path, "w", encoding="utf-8", errors="replace", buffering=1)
    os.dup2(log.fileno(), 1)
    os.dup2(log.fileno(), 2)
    sys.stdout = sys.stderr = log

    def send(message):
        reply.write(json.dumps(message) + "\n")
        reply.flush()

    block_network()
    try:
        device, encode = load_encoder(model_dir, requested_device)
    except Exception as error:
        send({"error": describe(error)})
        return 1
    send({"ready": True, "device": device})

    for line in sys.stdin.buffer:
        line = line.strip()
        if not line:
            continue
        try:
            texts = json.loads(line.decode("utf-8-sig"))["texts"]
            send({"vectors": encode(texts)})
        except Exception as error:
            send({"error": describe(error)})
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--device", choices=["cpu", "cuda"], default="cpu")
    parser.add_argument("--log", required=True)
    args = parser.parse_args()
    return serve(args.model, args.device, args.log)


if __name__ == "__main__":
    sys.exit(main())
