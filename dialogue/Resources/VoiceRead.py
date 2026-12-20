"""One on-device speech output worker; one of two offline backends per launch.
No input device, prompt files, or history."""
import json
import logging
import os
from pathlib import Path
import re
import subprocess as sp
import sys
import sysconfig
import threading

channel=sys.stdout
sys.stdout=sys.stderr
os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1",
                  HF_HUB_DISABLE_TELEMETRY="1", HF_HUB_DISABLE_IMPLICIT_TOKEN="1",
                  TOKENIZERS_PARALLELISM="false")
import numpy as np

def emit(state,ticket=0):
    print(json.dumps({"state":state,"id":ticket}),file=channel,flush=True)

QWEN="Qwen3-TTS-12Hz-0.6B-CustomVoice-8bit"
KOKORO="Kokoro-82M-zh-MLX"
ESPEAK="/opt/homebrew/bin/espeak-ng"
voices={"serena","vivian","aiden","dylan","uncle_fu"}
kokoro_voices={"zm_013","zm_029","zf_001","zf_003"}
effects="atempo=1.16,volume=5dB,alimiter=limit=0.95:level=false"
condition=threading.Condition()
revision=0
next_job=None
player=None
end=False

def reset():
    global revision,next_job
    revision+=1
    next_job=None
    if player and player.poll() is None:
        try:
            player.terminate()
        except ProcessLookupError:
            pass

def reader():
    global next_job,end
    try:
        while True:
            line=sys.stdin.buffer.readline(4097)
            if not line or len(line)>4096 or not line.endswith(b"\n"):
                return
            m=json.loads(line)
            with condition:
                reset()
                if m.get("op")=="end":
                    return
                if m.get("op")=="speak":
                    text=m["text"]
                    voice=m["voice"]
                    ticket=m["id"]
                    if voice not in voices or not isinstance(ticket,int) or not 0<len(text)<=210 or not text.isprintable():
                        emit("failed",ticket)
                        continue
                    next_job=(revision,ticket,voice,text)
                    condition.notify()
                    del text
            del m,line
    finally:
        with condition:
            reset()
            end=True
            condition.notify()

def frames(model,text,voice,limit):
    mx.random.seed(543)
    try:
        for chunk in model.generate(text=text,voice=voice,lang_code="chinese",
                    temperature=.5,stream=True,streaming_interval=.4,max_tokens=limit,verbose=False):
            data=np.asarray(chunk.audio).reshape(-1).astype("<f4")
            if data.size and np.isfinite(data).all():
                yield data
    finally:
        model.speech_tokenizer.decoder.reset_streaming_state()

def qwen_audio(model,text,voice):
    return frames(model,text,voice,min(700,max(72,len(text)*6+20)))

# ---- Kokoro: boundary segmentation --------------------------------------------------
# Texts up to WHOLE go out in one piece. Longer ones open with a clause of about FIRST
# characters for an early first sound, then sentences or clause groups of about SOFT.
# A run without punctuation is only cut above HARD, at a space or between two Han
# characters, so identifiers, paths, versions and call arguments stay in one piece.
WHOLE,FIRST,SOFT,HARD,LEAST=26,14,36,56,4
STRONG="。！？；…"
WEAK="，、："
TAIL=STRONG+WEAK+"”’」』）》】〕)]}"

def weight(text):
    return sum(map(str.isalnum,text))

def boundary(text,i,depth):
    c=text[i]
    if c in STRONG:
        return 2
    if c in WEAK:
        return 1
    if depth or c not in ".!?;,":
        return 0
    after=text[i+1:i+2]
    if after and after.isascii() and not after.isspace():
        return 0
    if c==".":
        before=text[max(0,i-2):i]
        last=before[-1:]
        if last.isdigit():
            return 0
        # A lone letter before the dot is an initial or an abbreviation, not a sentence end.
        if last.isascii() and last.isalpha() and not (len(before)==2 and before[0].isascii() and before[0].isalpha()):
            return 0
    return 1 if c in ",;" else 2

def clauses(text):
    out=[]
    start=depth=i=0
    while i<len(text):
        c=text[i]
        if c in "([{":
            depth+=1
        elif c in ")]}":
            depth=max(0,depth-1)
        kind=boundary(text,i,depth)
        i+=1
        if kind:
            while i<len(text) and text[i] in TAIL:
                if text[i] in STRONG:
                    kind=2
                if text[i] in ")]}":
                    depth=max(0,depth-1)
                i+=1
            out.append((text[start:i],kind==2))
            start=i
    if start<len(text):
        out.append((text[start:],True))
    return out

def seam(a,b):
    if a.isspace() or b.isspace() or not (a.isascii() or a.isalnum()):
        return 3
    if "\u4e00"<=a<="\u9fff" and "\u4e00"<=b<="\u9fff":
        return 2 if a in "的了着过吗呢吧啊" else 1
    return 0

def hard(piece):
    out=[]
    while len(piece)>HARD:
        best=rank=0
        for i in range(HARD//2,min(HARD,len(piece)-HARD//4)+1):
            r=seam(piece[i-1],piece[i])
            if r and r>=rank:
                best,rank=i,r
        if not best:
            best=next((i for i in range(HARD+1,len(piece)) if seam(piece[i-1],piece[i])),0)
        if not best:
            break
        out.append(piece[:best])
        piece=piece[best:]
    out.append(piece)
    return out

def pieces(text):
    text=text.strip()
    if not weight(text):
        return []
    if len(text)<=WHOLE:
        return [text]
    out=[]
    cur=""
    for clause,strong in clauses(text):
        if weight(cur)>=LEAST and len(cur)+len(clause)>(SOFT if out else FIRST):
            out.append(cur)
            cur=""
        cur+=clause
        if strong and weight(cur)>=LEAST:
            out.append(cur)
            cur=""
    if weight(cur)>=LEAST or not out:
        out.append(cur)
    else:
        out[-1]+=cur
    done=[]
    for piece in out:
        for chunk in hard(piece):
            chunk=chunk.strip()
            if done and not weight(chunk):
                done[-1]+=chunk
            elif chunk:
                done.append(chunk)
    return done

# ---- Kokoro: English inside Chinese -------------------------------------------------
# Order per word: fixed spelling rules, the packaged gold lexicon, espeak-ng, and as the
# last resort letter names, so an English word is never dropped without a sound.
VOCAB=frozenset("AIOWYbdfhijklmnpstuvwzæðŋɑɔəɛɜ\u0261ɪɹɾʃʊʌʒʤʧˈˌθᵊᵻʔ")
VOWELS=frozenset("AIOWYiuæɑɔəɛɜɪʊʌᵊᵻ")
LETTER=dict(zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ",
                ("ˈA bˈi sˈi dˈi ˈi ˈɛf ʤˈi ˈAʧ ˈI ʤˈA kˈA ˈɛl ˈɛm ˈɛn ˈO pˈi kjˈu ˈɑɹ ˈɛs tˈi "
                 "jˈu vˈi dˈʌbəlju ˈɛks wˈI zˈi").split()))
# Abbreviations read letter by letter in any case; none of them is an everyday word.
SPELL=frozenset(("api url uri cpu gpu npu usb sdk cli gui tui ui ux id ip ai io os ios qa ci ide "
                 "uuid asr tts llm utf aws ieee hdmi nvme gpio fpga uefi ocr eof eol iot oem odm "
                 "kpi faq diy vip ceo cto cfo usa uk eu npm pdf sql html http https css xml csv "
                 "ssh dns tcp udp vpn mcp nlp gpt mlx").split())
# Short all-capital tokens that are still read as words.
SAY=frozenset(("ram rom lan wan pin sim rag gif mac arm app git pip zip tar vim jar bug get put "
               "set and not for all new end key max min log run yes off out top can bin lib dev "
               "gan nas nat sum add fix use raw hex").split())
# espeak-ng en-us IPA (--ipa=3 ties with U+200D) to the Kokoro US phoneme set.
E2M=(("a\u200dɪ","I"),("a\u200dʊ","W"),("e\u200dɪ","A"),("o\u200dʊ","O"),("ɔ\u200dɪ","Y"),
     ("d\u200dʒ","ʤ"),("t\u200dʃ","ʧ"),("\u200d",""),("\u200c",""),("\u200b",""),
     ("ʔˌn\u0329","tᵊn"),("ʔn\u0329","tᵊn"),("ʔn","tᵊn"),
     ("aɪ","I"),("aʊ","W"),("eɪ","A"),("oʊ","O"),("ɔɪ","Y"),("dʒ","ʤ"),("tʃ","ʧ"),
     ("ɜːɹ","ɜɹ"),("ɜː","ɜɹ"),("ɝ","ɜɹ"),("ɚ","əɹ"),("ɪə","iə"),("əl","ᵊl"),("ː",""),
     ("r","ɹ"),("ɐ","ə"),("ɒ","ɑ"),("a","ɑ"),("e","A"),("o","ɔ"),("g","\u0261"),
     ("ɫ","l"),("ɬ","l"),("x","k"),("ç","k"),("ʔ","t"),("ʲ",""),("\u0303",""))
lexicon={}

def load_lexicon(path):
    try:
        with open(path,encoding="utf-8") as file:
            table=json.load(file)
    except (OSError,ValueError):
        return {}
    return table if isinstance(table,dict) else {}

def gold(*keys):
    for key in keys:
        found=lexicon.get(key)
        if isinstance(found,dict):
            found=found.get("DEFAULT")
        if isinstance(found,str) and found and VOCAB.issuperset(found):
            return found
    return ""

def spell(word):
    names=[LETTER[c] for c in word.upper() if c in LETTER]
    return "".join(n.replace("ˈ","ˌ") for n in names[:-1])+"".join(names[-1:])

def adapt(ipa):
    for old,new in E2M:
        ipa=ipa.replace(old,new)
    ipa=re.sub("(\\S)\u0329","ᵊ\\1",ipa)
    words=("".join(c for c in word if c in VOCAB) for word in ipa.split())
    return " ".join(word for word in words if word)

def espeak(word):
    # Fixed program and arguments; one ASCII word arrives on stdin and -q keeps it silent.
    done=sp.run([ESPEAK,"-q","--ipa=3","-v","en-us","--stdin"],input=word.encode("ascii")+b"\n",
                stdout=sp.PIPE,stderr=sp.DEVNULL,timeout=3)
    return "" if done.returncode else done.stdout.decode("utf-8","ignore")

def said(word):
    try:
        sounds=adapt(espeak(word))
    except (OSError,ValueError,sp.SubprocessError):
        return ""
    return sounds if VOWELS.intersection(sounds) else ""

def part(p):
    low=p.lower()
    if len(p)==1 or low in SPELL:
        return spell(p)
    voiced=bool(set("aeiouy").intersection(low))
    if p.isupper() and low not in SAY and (len(p)<4 or not voiced):
        return spell(p)
    found=gold(p,low)
    if found or not voiced:
        return found or spell(p)
    return said(low if p.isupper() and len(p)<4 else p) or spell(p)

def token(t):
    if t.islower() or t.isupper() or t[1:].islower() or "'" in t:
        return part(t)
    return gold(t) or " ".join(part(p) for p in re.findall("[A-Z]+(?![a-z])|[A-Z]?[a-z]+",t))

def english(phrase):
    return " ".join(filter(None,map(token,re.findall("[A-Za-z]+(?:'[A-Za-z]+)*",phrase))))

# ---- Kokoro: level and synthesis ----------------------------------------------------
def shape(data):
    if not np.isfinite(data).all():
        raise ValueError("audio")
    loud=np.flatnonzero(np.abs(data)>.006)
    if not loud.size:
        return None
    # Keep 25 ms before the first and 90 ms after the last audible sample at 24 kHz.
    out=data[max(0,int(loud[0])-600):int(loud[-1])+2161].astype("<f4")
    rms=float(np.sqrt(np.mean(np.square(out,dtype="f8"))))
    out*=np.float32(min(.133/rms,.78/float(np.abs(out).max()),6.))
    edge=min(96,out.size//2)
    ramp=np.linspace(0,1,edge,endpoint=False,dtype="<f4")
    out[:edge]*=ramp
    out[out.size-edge:]*=ramp[::-1]
    return out

def kokoro_audio(model,text,voice):
    for piece in pieces(text):
        found=[np.asarray(p.audio).reshape(-1).astype("<f4")
               for p in model.generate(text=piece,voice=voice,speed=1.015,lang_code="z")]
        del piece
        data=shape(np.concatenate(found)) if found else None
        if data is None:
            raise RuntimeError("silent")
        yield data

def prepare(model,lang):
    global lexicon
    import misaki
    from misaki.zh import ZHG2P
    if Path(misaki.__file__).resolve().parent.parent!=lang.resolve():
        raise ValueError("language")
    if not said("startup"):
        raise ValueError("phonemizer")
    lexicon=load_lexicon(lang/"misaki"/"data"/"us_gold.json")
    class Bounded(ZHG2P):
        # Longer phoneme strings would be cut by the model; fail the reply instead.
        def __call__(self,text,*rest,**more):
            result=super().__call__(text,*rest,**more)
            if len(result[0] if isinstance(result,tuple) else result)>510:
                raise OverflowError("phonemes")
            return result
    model._get_pipeline("z").g2p=Bounded(version="1.1",en_callable=english)

backend=qwen_audio

def play(model,job,check):
    global player
    rev,ticket,voice,text=job
    playback=None
    blocks=backend(model,text,voice)
    try:
        for pcm in blocks:
            with condition:
                if rev!=revision or end:
                    return
                if playback is None:
                    # Test the identical tempo and gain chain against a null sink in QA.
                    args=["-nostats","-probesize","32","-analyzeduration","1","-f","f32le",
                          "-ar","24000","-ch_layout","mono"]
                    if check:
                        cmd=["/opt/homebrew/bin/ffmpeg","-nostdin","-v","error",*args,"-i","pipe:0",
                             "-af",effects,"-f","null","-"]
                    else:
                        cmd=["/opt/homebrew/bin/ffplay","-v","error","-nodisp","-autoexit",*args,
                             "-af",effects,"-i","pipe:0"]
                    playback=sp.Popen(cmd,stdin=sp.PIPE,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
                    player=playback
                    emit("first",ticket)
            playback.stdin.write(pcm.tobytes())
            playback.stdin.flush()
        if not playback:
            raise RuntimeError("empty")
        playback.stdin.close()
        status=playback.wait(timeout=65)
        with condition:
            if rev==revision:
                emit("played" if not status else "failed",ticket)
    except Exception:
        with condition:
            if rev==revision:
                emit("failed",ticket)
    finally:
        blocks.close()
        if playback and playback.poll() is None:
            playback.terminate()
            try: playback.wait(2)
            except sp.TimeoutExpired: playback.kill();playback.wait()
        with condition:
            player=None

def main():
    global next_job,voices,backend,effects,mx
    root=Path(sys.argv[1])
    kokoro=root.name==KOKORO
    if root.name not in (QWEN,KOKORO) or not root.is_absolute() or any(root.rglob("*.py")):
        raise ValueError("model")
    if kokoro:
        if not (root/"model.safetensors").is_file() or not all((root/"voices"/(v+".safetensors")).is_file() for v in kokoro_voices):
            raise ValueError("weights")
        if not os.access(ESPEAK,os.X_OK):
            raise ValueError("phonemizer")
    elif not (root/"model.safetensors").is_file() or not (root/"speech_tokenizer/model.safetensors").is_file():
        raise ValueError("weights")
    check=sys.argv[2:]==["--check"]
    cue=kokoro and sys.argv[2:]==["--prepare-cue"]
    if not (check or cue) and not os.access("/opt/homebrew/bin/ffplay",os.X_OK):
        raise ValueError("player")
    if kokoro:
        # Never import executable code from a model folder.
        lang=Path(sysconfig.get_path("purelib"))
        logging.disable(logging.CRITICAL)
        voices,backend,effects=kokoro_voices,kokoro_audio,"alimiter=limit=0.95:level=false"
    import mlx.core as mx
    from mlx_audio.tts.utils import load_model
    if not cue:
        threading.Thread(target=reader,daemon=True).start()
    model=load_model(str(root),strict=True)
    mx.eval(model.parameters())
    if kokoro:
        if getattr(model,"sample_rate",24000)!=24000:
            raise ValueError("format")
        prepare(model,lang)
        if cue:
            # Setup only: synthesize one fixed phrase, never microphone or user text.
            import io
            import wave
            pcm=next(kokoro_audio(model,"请讲。","zf_001"))
            if not 4800 < pcm.size < 24000:
                raise ValueError("cue duration")
            data=io.BytesIO()
            with wave.open(data,"wb") as output:
                output.setparams((1,2,24000,0,"NONE",""))
                output.writeframes((pcm*32767).astype("<i2").tobytes())
            channel.buffer.write(data.getvalue())
            return
        warm=kokoro_audio(model,"你好，Python 测试开始。","zf_001")
    else:
        if model.sample_rate!=24000:
            raise ValueError("format")
        warm=frames(model,"我们开始吧。","aiden",28)
    for _ in warm:
        if end: return
    emit("ready")
    while not end:
        with condition:
            condition.wait_for(lambda: end or next_job is not None)
            if end: return
            job=next_job
            next_job=None
        play(model,job,check)
        del job

if __name__=="__main__":
    main()
