import json
import os
import pickle
import re

import numpy as np
import streamlit as st
from huggingface_hub import HfApi, hf_hub_download

import model_np

REPO = os.environ.get("MODEL_REPO", "hamza-talal/hams-demo-weights")
TOKEN = st.secrets.get("HF_TOKEN", os.environ.get("HF_TOKEN", "")) or None
SYS = ("انت مساعد مصري بترد بالمصري، كلامك قصير ومباشر، "
       "ولو مش عارف حاجة بتقول مش عارف.")

st.set_page_config(page_title="همس — موديل مصري", page_icon="🗣️", layout="centered")


@st.cache_resource(show_spinner=False)
def load():
    api = HfApi(token=TOKEN) if TOKEN else HfApi()
    files = [f for f in api.list_repo_files(REPO) if re.match(r"^params_step_\d+\.pkl$", f)]
    if not files:
        raise RuntimeError("مفيش ملف أوزان في المستودع")
    files.sort(key=lambda f: int(re.search(r"\d+", f).group()))
    newest = files[-1]
    pkl = hf_hub_download(REPO, newest, token=TOKEN)
    spm_path = hf_hub_download(REPO, "spm64k.model", token=TOKEN)
    ck = pickle.load(open(pkl, "rb"))
    model = model_np.Hams(ck)
    import sentencepiece as spm
    sp = spm.SentencePieceProcessor(model_file=spm_path)
    return model, sp, newest, model.step


def prompt_ids(sp, msg, history):
    ids = [sp.piece_to_id("<|system|>")] + sp.encode("\n" + SYS + "\n")
    for u, a in list(history)[-4:]:
        ids += [sp.piece_to_id("<|user|>")] + sp.encode("\n" + u + "\n")
        ids += [sp.piece_to_id("<|assistant|>")] + sp.encode("\n" + a + "\n") + [sp.piece_to_id("<|end|>")]
    ids += [sp.piece_to_id("<|user|>")] + sp.encode("\n" + msg + "\n") + [sp.piece_to_id("<|assistant|>")]
    return ids


BANNED_SUB = ["سكس", "شرموط", "قحبة", "sex", "porn"]
BANNED_WORD = {"زب", "نيك", "كسم", "طيز", "خول", "عرص", "لبوة", "متناك"}


def clean(text):
    low = text.lower()
    if any(w in low for w in BANNED_SUB):
        return False
    words = re.split(r"[^\w]+", low)
    return not any(w in BANNED_WORD for w in words)


def stream_reply(model, sp, ids, max_new=45, temp=0.85, top_k=40, seed=0):
    end = sp.piece_to_id("<|end|>")
    rng = np.random.default_rng(seed)
    out = []
    for _ in range(max_new):
        lg = model.logits(ids, keep_last=True)[0].astype(np.float64) / temp
        top = np.argsort(lg)[-top_k:]
        p = np.exp(lg[top] - lg[top].max())
        p /= p.sum()
        nxt = int(rng.choice(top, p=p))
        if nxt == end:
            break
        ids.append(nxt)
        out.append(nxt)
        yield sp.decode(out)


st.markdown(
    """
    <style>
    .stApp { direction: rtl; }
    textarea, .stChatMessage { direction: rtl; text-align: right; }
    </style>
    """,
    unsafe_allow_html=True,
)

st.title("همس — موديل مصري")
st.caption("موديل 80.3 مليون بارامتر بيتدرب من الصفر على الكلام المصري. لسه في أول الطريق، فممكن يكرر نفسه أو يهذي.")

try:
    model, sp, newest, step = load()
    st.caption(f"بيشتغل على checkpoint: {newest} · خطوة {step:,}")
except Exception as e:
    st.error(f"مش قادر أحمّل الموديل: {e}")
    st.stop()

if "hist" not in st.session_state:
    st.session_state.hist = []

for u, a in st.session_state.hist:
    with st.chat_message("user"):
        st.write(u)
    with st.chat_message("assistant"):
        st.write(a)

msg = st.chat_input("اكتب بالمصري…")
if msg:
    st.session_state.hist.append([msg, ""])
    with st.chat_message("user"):
        st.write(msg)
    with st.chat_message("assistant"):
        box = st.empty()
        text = ""
        for partial in stream_reply(model, sp, prompt_ids(sp, msg, st.session_state.hist[:-1])):
            text = partial
            box.write(text)
        if not text or not clean(text):
            text = "الموديل طلع كلام مش مفهوم أو مش مناسب المرة دي، جرّب تاني."
        box.write(text)
        st.session_state.hist[-1][1] = text
