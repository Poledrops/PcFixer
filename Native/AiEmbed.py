"""PCFixer local embedding worker. Reads texts from a JSON file and writes normalized vectors.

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


def embed_with_sentence_transformers(model_dir, texts, device, dtype):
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
    vectors = model.encode(texts, prompt_name=prompt, batch_size=1, normalize_embeddings=True, show_progress_bar=False)
    return [[float(value) for value in vector] for vector in vectors]


def embed_with_transformers(model_dir, texts, device, dtype):
    import torch
    from transformers import AutoModel, AutoTokenizer

    tokenizer = AutoTokenizer.from_pretrained(model_dir, trust_remote_code=True, local_files_only=True)
    model = AutoModel.from_pretrained(model_dir, trust_remote_code=True, local_files_only=True, torch_dtype=dtype)
    model.to(device).eval()
    limit = min(int(getattr(model.config, "max_position_embeddings", 512) or 512), 512)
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


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--model", required=True)
    parser.add_argument("--request", required=True)
    parser.add_argument("--response", required=True)
    parser.add_argument("--device", choices=["cpu", "cuda"], default="cpu")
    args = parser.parse_args()

    block_network()
    with open(args.request, "r", encoding="utf-8-sig") as handle:
        texts = json.load(handle)["texts"]

    import torch

    device = "cuda" if args.device == "cuda" and torch.cuda.is_available() else "cpu"
    dtype = torch.bfloat16
    model_dir = os.path.abspath(args.model)
    if os.path.isfile(os.path.join(model_dir, "modules.json")):
        vectors = embed_with_sentence_transformers(model_dir, texts, device, dtype)
    else:
        vectors = embed_with_transformers(model_dir, texts, device, dtype)

    with open(args.response, "w", encoding="utf-8") as handle:
        json.dump({"device": device, "vectors": vectors}, handle)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:  # The caller shows the last line to the user.
        sys.stderr.write("%s: %s\n" % (type(error).__name__, error))
        sys.exit(1)
