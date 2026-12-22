"""Loopback-only E5 reranker. The client supplies only eligible rules."""
from functools import lru_cache
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import json

import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

root = Path("/opt/andline/e5/model")
tokenizer = Tokenizer.from_file(str(root / "tokenizer.json"))
tokenizer.enable_truncation(max_length=128)
options = ort.SessionOptions()
options.intra_op_num_threads = 2
model = ort.InferenceSession(str(root / "model.onnx"), options, providers=["CPUExecutionProvider"])


@lru_cache(maxsize=4096)
def embed(text):
    ids = np.array([tokenizer.encode(text).ids], dtype=np.int64)
    inputs = {"input_ids": ids, "attention_mask": np.ones_like(ids),
              "token_type_ids": np.zeros_like(ids)}
    hidden = model.run(None, {p.name: inputs[p.name] for p in model.get_inputs()})[0]
    vector = hidden[0].mean(axis=0)
    return vector / max(np.linalg.norm(vector), 1e-8)


def search(query, rules):
    vector = embed("query: " + query)
    scores = [(r["id"], float(vector @ embed("passage: " + r["text"]))) for r in rules]
    ranked = sorted(scores, key=lambda x: -x[1])[:5]
    cutoff = max(0.78, ranked[0][1] - 0.035) if ranked else 1.0
    return [key for key, score in ranked if score >= cutoff]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        size = int(self.headers.get("Content-Length", 0))
        if self.path != "/search" or not 0 < size <= 2_000_000:
            return self.send_error(400)
        try:
            request = json.loads(self.rfile.read(size))
            data = json.dumps(search(request["query"], request["rules"])).encode()
        except (ValueError, KeyError, TypeError):
            return self.send_error(422)
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        try:
            self.wfile.write(data)
        except BrokenPipeError:
            pass


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", 8096), Handler).serve_forever()
