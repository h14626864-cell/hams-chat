"""Numpy inference for Hams (80M, JAX-trained). Weights are fp16; compute in fp32."""
import numpy as np


class Hams:
    def __init__(self, ck):
        cfg = dict(ck["cfg"])
        cfg["vocab_size"] = 64000
        self.cfg = cfg
        self.step = ck.get("step")
        P = ck["params"]
        self.n_head = cfg["n_head"]
        self.n_embd = cfg["n_embd"]
        self.hd = self.n_embd // self.n_head
        self.wte = P["wte"].astype(np.float32)
        self.ln_f = P["ln_f"].astype(np.float32)
        self.layers = [{k: v.astype(np.float32) for k, v in L.items()} for L in P["layers"]]

    # --- building blocks ---
    def _rms(self, x, g, eps=1e-6):
        return x / np.sqrt((x * x).mean(-1, keepdims=True) + eps) * g

    @staticmethod
    def _gelu(x):
        return 0.5 * x * (1 + np.tanh(0.7978845608028654 * (x + 0.044715 * x ** 3)))

    def _rope(self, T):
        half = self.hd // 2
        inv = 1.0 / (10000.0 ** (np.arange(half, dtype=np.float32) / half))
        ang = np.outer(np.arange(T, dtype=np.float32), inv)
        return np.cos(ang)[:, None, :], np.sin(ang)[:, None, :]

    @staticmethod
    def _rope_apply(x, cos, sin):
        x1, x2 = x[..., 0::2], x[..., 1::2]
        o = np.empty_like(x)
        o[..., 0::2] = x1 * cos - x2 * sin
        o[..., 1::2] = x1 * sin + x2 * cos
        return o

    def logits(self, tokens, keep_last=True):
        T = len(tokens)
        x = self.wte[tokens]
        cos, sin = self._rope(T)
        mask = np.triu(np.full((T, T), -1e30, dtype=np.float32), 1)
        H, hd = self.n_head, self.hd
        for L in self.layers:
            h = self._rms(x, L["ln1"])
            q = self._rope_apply((h @ L["wq"]).reshape(T, H, hd), cos, sin).transpose(1, 0, 2)
            k = self._rope_apply((h @ L["wk"]).reshape(T, H, hd), cos, sin).transpose(1, 0, 2)
            v = (h @ L["wv"]).reshape(T, H, hd).transpose(1, 0, 2)
            s = (q @ k.transpose(0, 2, 1)) / np.sqrt(hd) + mask
            s = np.exp(s - s.max(-1, keepdims=True))
            s /= s.sum(-1, keepdims=True)
            x = x + (s @ v).transpose(1, 0, 2).reshape(T, self.n_embd) @ L["wo"]
            h = self._rms(x, L["ln2"])
            x = x + self._gelu(h @ L["fc"]) @ L["proj"]
        x = self._rms(x, self.ln_f)
        if keep_last:
            return (x[-1] @ self.wte.T)[None]
        return x @ self.wte.T
