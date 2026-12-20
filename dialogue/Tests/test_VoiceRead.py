"""Offline unit tests for VoiceRead.py.

Run:  python3.13 -I -u -B test_VoiceRead.py
Needs numpy only. No model, no sound device, no network and no real child process:
the player and espeak-ng are replaced by fakes, and every sample text is made up.
"""
import io
import json
from pathlib import Path
import sys
import types
import unittest
from unittest import mock

import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parents[1]/"Resources"))
_stdout=sys.stdout
import VoiceRead
sys.stdout=_stdout

LONG=("先打开 main.py，然后把 v1.2.3 改成 v1.3.0，再调用 np.zeros(3, 4) 看看结果。"
      "最后访问 example.com/a?b=1 确认一下，没问题就提交。")
TERMS=("main.py","v1.2.3","v1.3.0","np.zeros(3, 4)","example.com/a?b=1")
BLOCK=np.zeros(240,"<f4")
TONE=np.tile(np.array([.1,-.1],"<f4"),2400)

def squeeze(text):
    return "".join(text.split())

class Pipe:
    def __init__(self,owner):
        self.owner=owner
        self.size=0
        self.closed=False
    def write(self,data):
        if self.owner.code is not None:
            raise BrokenPipeError
        self.size+=len(data)
    def flush(self):
        pass
    def close(self):
        self.closed=True

class Player:
    made=[]
    def __init__(self,cmd,**options):
        self.cmd=cmd
        self.code=None
        self.stdin=Pipe(self)
        Player.made.append(self)
    def poll(self):
        return self.code
    def terminate(self):
        if self.code is None:
            self.code=-15
    def kill(self):
        self.code=-9
    def wait(self,timeout=None):
        if self.code is None:
            self.code=0
        return self.code

class Interrupted(Player):
    def wait(self,timeout=None):
        with VoiceRead.condition:
            VoiceRead.reset()
        return super().wait(timeout)

class Feed:
    def __init__(self,*messages):
        self.lines=[json.dumps(m).encode()+b"\n" for m in messages]
        self.seen=None
    def readline(self,limit):
        if self.lines:
            return self.lines.pop(0)
        self.seen=(VoiceRead.revision,VoiceRead.next_job)
        return b""

class Model:
    def __init__(self,*audio):
        self.audio=audio
        self.calls=[]
    def generate(self,**options):
        self.calls.append(options)
        for audio in self.audio:
            yield types.SimpleNamespace(audio=audio)

class Case(unittest.TestCase):
    def setUp(self):
        VoiceRead.revision=0
        VoiceRead.next_job=None
        VoiceRead.player=None
        VoiceRead.end=False
        Player.made=[]
        self.out=io.StringIO()
        self.swap(VoiceRead,"channel",self.out)
        self.swap(VoiceRead.sp,"Popen",Player)
        self.swap(VoiceRead.sp,"run",mock.Mock(side_effect=AssertionError("no child process in tests")))
    def swap(self,owner,name,value):
        patcher=mock.patch.object(owner,name,value)
        patcher.start()
        self.addCleanup(patcher.stop)
    def states(self):
        return [json.loads(line) for line in self.out.getvalue().splitlines()]

class Segmentation(Case):
    def test_short_text_is_one_piece(self):
        self.assertEqual(VoiceRead.pieces("今天的虚构天气不错，适合 Python 练习。"),
                         ["今天的虚构天气不错，适合 Python 练习。"])
    def test_long_text_opens_early_and_keeps_terms_whole(self):
        found=VoiceRead.pieces(LONG)
        self.assertGreaterEqual(len(found),3)
        self.assertEqual(found[0],"先打开 main.py，")
        self.assertEqual(squeeze("".join(found)),squeeze(LONG))
        for term in TERMS:
            self.assertEqual(sum(term in piece for piece in found),1,term)
        for piece in found:
            self.assertLessEqual(len(piece),VoiceRead.HARD)
    def test_closing_quote_stays_with_its_sentence(self):
        self.assertIn("\u201d",VoiceRead.TAIL)
        text="他认真地说：\u201c这个虚构的方案今天就可以开始执行。\u201d然后大家都同意了这个安排。"
        self.assertEqual(VoiceRead.pieces(text),
                         ["他认真地说：","\u201c这个虚构的方案今天就可以开始执行。\u201d","然后大家都同意了这个安排。"])
    def test_run_without_punctuation_is_capped(self):
        text="测"*150
        found=VoiceRead.pieces(text)
        self.assertEqual("".join(found),text)
        self.assertEqual([len(piece) for piece in found],[56,56,38])
    def test_forced_cut_lands_on_spaces(self):
        found=VoiceRead.pieces(" ".join(["word"]*30))
        self.assertGreater(len(found),1)
        words=[word for piece in found for word in piece.split()]
        self.assertEqual(words,["word"]*30)
        for piece in found:
            self.assertLessEqual(len(piece),VoiceRead.HARD)
    def test_long_token_is_never_cut(self):
        for text in ("a"*100,"x"*40+"."+"y"*40,"path/to/"+"module_"*12+"name.py"):
            self.assertEqual(VoiceRead.pieces(text),[text])
    def test_dots_inside_numbers_and_initials_do_not_end_a_sentence(self):
        text="虚构的版本号是 3. 14 而不是别的数字，另外缩写 e. g. 也不能在这里被拆开，然后继续说明。"
        found=VoiceRead.pieces(text)
        self.assertEqual(squeeze("".join(found)),squeeze(text))
        self.assertEqual(sum("3. 14" in piece for piece in found),1)
        self.assertEqual(sum("e. g." in piece for piece in found),1)
    def test_nothing_speakable_gives_nothing(self):
        self.assertEqual(VoiceRead.pieces("……！？"),[])
        self.assertEqual(VoiceRead.pieces("   "),[])

class English(Case):
    def setUp(self):
        super().setUp()
        self.asked=[]
        self.table={"Codex":"kˈo\u200dʊdɛks","bad":"bˈæd","Pull":"pˈʊl","Request":"ɹᵻkwˈɛst",
                    "install":"ɪnstˈɔːl","JSON":"dʒˈeɪsən","ram":"ɹˈæm"}
        self.swap(VoiceRead,"espeak",self.espeak)
        self.swap(VoiceRead,"lexicon",{"python":"pˈIθɑn","git":"\u0261ˈɪt","hub":"hˈʌb","mac":"mˈæk",
                                       "downloads":{"DEFAULT":"dˈWnlˌOdz","VERB":"x"},"bad":"b@d"})
    def espeak(self,word):
        self.asked.append(word)
        return self.table[word]
    def test_tables_are_consistent(self):
        self.assertEqual(len(VoiceRead.LETTER),26)
        self.assertTrue(all(VoiceRead.VOCAB.issuperset(name) for name in VoiceRead.LETTER.values()))
        self.assertTrue(VoiceRead.VOWELS<=VoiceRead.VOCAB)
        self.assertIn("\u0261",VoiceRead.VOCAB)
        self.assertNotIn("g",VoiceRead.VOCAB)
        self.assertFalse(VoiceRead.SPELL&VoiceRead.SAY)
    def test_espeak_ipa_becomes_kokoro_phonemes(self):
        for ipa,want in (("dˈa\u200dʊnlo\u200dʊdz","dˈWnlOdz"),("",""),
                         (" \u0261ˈɪt hˈʌb\n","\u0261ˈɪt hˈʌb"),("kˈo\u200dʊdɛks","kˈOdɛks"),
                         ("pˈa\u200dɪθən","pˈIθən"),("dʒˈeɪsən","ʤˈAsən"),("tʃˈɜːtʃ","ʧˈɜɹʧ"),
                         ("bˈɛɾɚ","bˈɛɾəɹ"),("bˈʌʔn\u0329","bˈʌtᵊn"),("mˈoːɹ","mˈɔɹ"),
                         ("ɐbˈa\u200dʊt","əbˈWt"),("ɹˈɛd","ɹˈɛd"),("rˈɛd","ɹˈɛd")):
            self.assertEqual(VoiceRead.adapt(ipa),want,ipa)
    def test_lexicon_comes_first(self):
        self.assertEqual(VoiceRead.english("GitHub"),"\u0261ˈɪt hˈʌb")
        self.assertEqual(VoiceRead.english("Python"),"pˈIθɑn")
        self.assertEqual(VoiceRead.english("Downloads"),"dˈWnlˌOdz")
        self.assertEqual(self.asked,[])
    def test_unknown_words_go_to_espeak(self):
        self.assertEqual(VoiceRead.english("Codex"),"kˈOdɛks")
        self.assertEqual(VoiceRead.english("Pull Request"),"pˈʊl ɹᵻkwˈɛst")
        self.assertEqual(VoiceRead.english("JSON"),"ʤˈAsən")
        self.assertEqual(self.asked,["Codex","Pull","Request","JSON"])
    def test_invalid_lexicon_entry_is_not_trusted(self):
        self.assertEqual(VoiceRead.english("bad"),"bˈæd")
        self.assertEqual(self.asked,["bad"])
    def test_abbreviations_are_spelled(self):
        self.assertEqual(VoiceRead.english("API"),"ˌApˌiˈI")
        self.assertEqual(VoiceRead.english("macOS"),"mˈæk ˌOˈɛs")
        self.assertEqual(VoiceRead.english("npm install"),"ˌɛnpˌiˈɛm ɪnstˈɔl")
        self.assertEqual(VoiceRead.english("USB-C"),"jˌuˌɛsbˈi sˈi")
        self.assertEqual(VoiceRead.english("RAM"),"ɹˈæm")
        self.assertEqual(self.asked,["install","ram"])
    def test_missing_phonemizer_never_drops_a_word(self):
        for failure in (OSError("gone"),VoiceRead.sp.TimeoutExpired("fixed",3)):
            with mock.patch.object(VoiceRead,"espeak",side_effect=failure):
                self.assertEqual(VoiceRead.english("Codex"),VoiceRead.spell("Codex"))
        with mock.patch.object(VoiceRead,"espeak",return_value="\n"):
            self.assertEqual(VoiceRead.english("Codex"),"sˌiˌOdˌiˌiˈɛks")
    def test_no_letters_no_sound(self):
        self.assertEqual(VoiceRead.english(" - ' "),"")

class Level(Case):
    def rms(self,data):
        return float(np.sqrt(np.mean(np.square(data,dtype="f8"))))
    def test_trim_keeps_25ms_lead_and_90ms_tail(self):
        data=np.concatenate([np.zeros(2400,"<f4"),TONE,np.zeros(4800,"<f4")])
        before=data.copy()
        out=VoiceRead.shape(data)
        self.assertTrue(np.array_equal(data,before))
        self.assertEqual(out.dtype,np.dtype("<f4"))
        self.assertEqual(out.size,600+4800+2160)
        self.assertAlmostEqual(self.rms(out),.133,delta=.001)
        self.assertLessEqual(float(np.abs(out).max()),.78)
    def test_peak_is_capped(self):
        data=np.full(4800,.01,"<f4")
        data[2400]=.9
        out=VoiceRead.shape(data)
        self.assertAlmostEqual(float(np.abs(out).max()),.78,delta=.001)
        self.assertLess(self.rms(out),.133)
    def test_faint_audio_is_not_blown_up(self):
        out=VoiceRead.shape(np.tile(np.array([.007,-.007],"<f4"),1200))
        self.assertLessEqual(float(np.abs(out).max()),.0421)
    def test_silence_is_not_amplified(self):
        self.assertIsNone(VoiceRead.shape(np.zeros(2400,"<f4")))
        self.assertIsNone(VoiceRead.shape(np.full(2400,.005,"<f4")))
        self.assertIsNone(VoiceRead.shape(np.zeros(0,"<f4")))
    def test_broken_audio_is_rejected(self):
        data=TONE.copy()
        data[7]=np.nan
        with self.assertRaises(ValueError):
            VoiceRead.shape(data)

class Kokoro(Case):
    def test_short_text_is_one_fixed_call(self):
        model=Model(TONE.reshape(1,-1))
        blocks=list(VoiceRead.kokoro_audio(model,"虚构的短句。","zf_001"))
        self.assertEqual(model.calls,[{"text":"虚构的短句。","voice":"zf_001","speed":1.015,"lang_code":"z"}])
        self.assertEqual(len(blocks),1)
        self.assertEqual((blocks[0].dtype,blocks[0].ndim),(np.dtype("<f4"),1))
    def test_long_text_is_one_call_per_piece(self):
        model=Model(TONE[:2400],TONE[2400:])
        blocks=list(VoiceRead.kokoro_audio(model,LONG,"zm_013"))
        self.assertEqual([call["text"] for call in model.calls],VoiceRead.pieces(LONG))
        self.assertEqual(len(blocks),len(model.calls))
    def test_silent_or_missing_piece_fails_instead_of_vanishing(self):
        for model in (Model(np.zeros((1,2400),"<f4")),Model()):
            with self.assertRaises(RuntimeError):
                list(VoiceRead.kokoro_audio(model,"虚构的短句。","zf_001"))
    def test_only_the_four_voices(self):
        self.assertEqual(VoiceRead.kokoro_voices,{"zm_013","zm_029","zf_001","zf_003"})

class Playback(Case):
    def play(self,source,check=True,rev=None):
        job=(VoiceRead.revision if rev is None else rev,7,"zf_001","虚构文本")
        with mock.patch.object(VoiceRead,"backend",source):
            VoiceRead.play(None,job,check)
        return self.states()
    def test_first_then_played(self):
        def source(model,text,voice):
            yield BLOCK
            yield BLOCK
        self.assertEqual(self.play(source),[{"state":"first","id":7},{"state":"played","id":7}])
        self.assertEqual(len(Player.made),1)
        self.assertEqual(Player.made[0].stdin.size,2*BLOCK.nbytes)
        self.assertTrue(Player.made[0].stdin.closed)
        self.assertIsNone(VoiceRead.player)
    def test_check_uses_the_null_sink(self):
        def source(model,text,voice):
            yield BLOCK
        self.play(source,check=True)
        self.play(source,check=False)
        silent,audible=(player.cmd for player in Player.made)
        self.assertEqual(silent[0],"/opt/homebrew/bin/ffmpeg")
        self.assertEqual(silent[-3:],["-f","null","-"])
        self.assertEqual(audible[0],"/opt/homebrew/bin/ffplay")
        self.assertIn(VoiceRead.effects,silent)
        self.assertIn(VoiceRead.effects,audible)
    def test_cancel_between_blocks_stays_quiet(self):
        def source(model,text,voice):
            yield BLOCK
            with VoiceRead.condition:
                VoiceRead.reset()
            yield BLOCK
        self.assertEqual(self.play(source),[{"state":"first","id":7}])
        self.assertEqual(Player.made[0].code,-15)
        self.assertEqual(Player.made[0].stdin.size,BLOCK.nbytes)
    def test_cancel_while_draining_stays_quiet(self):
        def source(model,text,voice):
            yield BLOCK
        with mock.patch.object(VoiceRead.sp,"Popen",Interrupted):
            self.assertEqual(self.play(source),[{"state":"first","id":7}])
    def test_backend_failure_reports_failed_once(self):
        def source(model,text,voice):
            yield BLOCK
            raise RuntimeError("backend")
        self.assertEqual(self.play(source),[{"state":"first","id":7},{"state":"failed","id":7}])
        self.assertEqual(Player.made[0].code,-15)
    def test_backend_failure_after_cancel_stays_quiet(self):
        def source(model,text,voice):
            yield BLOCK
            with VoiceRead.condition:
                VoiceRead.reset()
            raise RuntimeError("backend")
        self.assertEqual(self.play(source),[{"state":"first","id":7}])
    def test_stale_job_never_starts(self):
        def source(model,text,voice):
            yield BLOCK
        self.assertEqual(self.play(source,rev=VoiceRead.revision-1),[])
        self.assertEqual(Player.made,[])
    def test_empty_backend_fails(self):
        def source(model,text,voice):
            return
            yield
        self.assertEqual(self.play(source),[{"state":"failed","id":7}])

class Slot(Case):
    def read(self,*messages):
        feed=Feed(*messages)
        with mock.patch.object(sys,"stdin",types.SimpleNamespace(buffer=feed)):
            VoiceRead.reader()
        return feed.seen
    def test_only_the_latest_speak_is_kept(self):
        seen=self.read({"op":"speak","id":1,"voice":"aiden","text":"虚构文本一"},
                       {"op":"speak","id":2,"voice":"aiden","text":"虚构文本二"})
        self.assertEqual(seen,(2,(2,2,"aiden","虚构文本二")))
        self.assertEqual(self.states(),[])
        self.assertTrue(VoiceRead.end)
        self.assertIsNone(VoiceRead.next_job)
    def test_stop_empties_the_slot(self):
        seen=self.read({"op":"speak","id":1,"voice":"aiden","text":"虚构文本一"},{"op":"stop"})
        self.assertEqual(seen,(2,None))
    def test_end_stops_reading(self):
        seen=self.read({"op":"end"},{"op":"speak","id":3,"voice":"aiden","text":"虚构文本三"})
        self.assertIsNone(seen)
        self.assertTrue(VoiceRead.end)
        self.assertIsNone(VoiceRead.next_job)
    def test_voice_set_follows_the_backend(self):
        with mock.patch.object(VoiceRead,"voices",VoiceRead.kokoro_voices):
            seen=self.read({"op":"speak","id":9,"voice":"aiden","text":"虚构文本九"},
                           {"op":"speak","id":10,"voice":"zf_003","text":"虚构文本十"})
        self.assertEqual(self.states(),[{"state":"failed","id":9}])
        self.assertEqual(seen,(2,(2,10,"zf_003","虚构文本十")))
    def test_oversized_text_is_refused(self):
        self.read({"op":"speak","id":4,"voice":"aiden","text":"字"*211})
        self.assertEqual(self.states(),[{"state":"failed","id":4}])

if __name__=="__main__":
    unittest.main()
