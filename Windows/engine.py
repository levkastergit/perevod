import json
import os
import re
import sys
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from functools import lru_cache
from pathlib import Path

MARKER = re.compile(r"\[\[W\d+\]\]")
MODELS = Path(sys.executable if getattr(sys, "frozen", False) else __file__).resolve().parent / "models"
EXPANSIONS = {
    "RU": {"oom": "out of mana", "brb": "be right back", "pls": "please", "plz": "please",
           "inv": "invite", "grp": "group", "thx": "thanks", "afk": "away from keyboard"},
    "EN": {"спс": "спасибо", "плиз": "пожалуйста", "плз": "пожалуйста", "инвайт": "приглашение",
           "ресни": "воскреси", "ресните": "воскресите", "хилер": "целитель", "хила": "целителя",
           "хил": "целитель", "лекарь": "целитель", "лекаря": "целителя", "лекарю": "целителю",
           "хилу": "целителю", "хилы": "целители"},
}
CONTEXT = {
    "RU": "Players are chatting in World of Warcraft about quests, group invitations, raids, loot and combat. "
          "A tank holds aggro, DPS deal damage, a kick interrupts a spell cast and a pull starts an encounter.",
    "EN": "Игроки общаются в чате World of Warcraft о квестах, группах, рейдах и добыче. "
          "Танк держит агро, хил лечит, ДД наносят урон, кик прерывает заклинание, а пул начинает бой.",
}


class TranslationError(Exception):
    pass


@lru_cache(maxsize=2)
def load_model(target):
    import ctranslate2
    import sentencepiece

    folder = MODELS / ("en_ru" if target == "RU" else "ru_en")
    if not (folder / "model" / "model.bin").is_file():
        raise TranslationError("Распакуйте архив полностью. Папка models должна лежать рядом с помощником.")
    tokenizer = sentencepiece.SentencePieceProcessor(model_file=str(folder / "sentencepiece.model"))
    translator = ctranslate2.Translator(str(folder / "model"), device="cpu", compute_type="auto",
                                       inter_threads=1, intra_threads=min(4, os.cpu_count() or 1))
    return tokenizer, translator


def neural(text, target):
    tokenizer, translator = load_model(target)
    tokens = tokenizer.encode(text, out_type=str)
    if len(tokens) > 400:
        raise TranslationError("Сообщение слишком длинное. Переведите его по частям.")
    result = translator.translate_batch([tokens], beam_size=5, max_decoding_length=512,
                                        replace_unknowns=True)[0].hypotheses[0]
    return tokenizer.decode(result).strip()


def offline(text, target):
    # Keep protected WoW tokens intact while letting the model see the whole sentence.
    # If it changes a numeric stand-in, translate the surrounding fragments separately.
    if target == "RU":
        # "Quest" normally means a mission here, not a search for something.
        text = re.sub(r"\bquests?\b", lambda m: "missions" if m[0].lower().endswith("s") else "mission",
                      text, flags=re.I)
    mapping = {}
    num = 70101

    def protect(match):
        nonlocal num
        while str(num) in text or str(num) in mapping:
            num += 1
        token = str(num)
        mapping[token] = match[0]
        return token

    masked = MARKER.sub(protect, text)
    result = neural(masked, target)
    if all(result.count(token) == 1 for token in mapping):
        for token, original in mapping.items():
            result = result.replace(token, original)
        return result
    chunks = re.split(r"(\[\[W\d+\]\])", text)
    for i, chunk in enumerate(chunks):
        if not MARKER.fullmatch(chunk) and chunk.strip():
            chunks[i] = re.match(r"^\s*", chunk)[0] + neural(chunk.strip(), target) + re.search(r"\s*$", chunk)[0]
    return "".join(chunks)


def deepl(text, target, key):
    if not key:
        raise TranslationError("Введите ключ DeepL в помощнике или выберите «На компьютере».")
    root = ET.Element("m")
    pieces = MARKER.split(text)
    root.text = pieces[0]
    for token, tail in zip(MARKER.findall(text), pieces[1:]):
        el = ET.SubElement(root, "w")
        el.text, el.tail = token, tail
    payload = {"text": [ET.tostring(root, encoding="unicode")], "tag_handling": "xml", "ignore_tags": ["w"],
               "source_lang": "EN" if target == "RU" else "RU", "target_lang": target if target == "RU" else "EN-US",
               "model_type": "prefer_quality_optimized", "context": CONTEXT[target]}
    host = "api-free.deepl.com" if key.endswith(":fx") else "api.deepl.com"
    request = urllib.request.Request("https://" + host + "/v2/translate", json.dumps(payload).encode(),
                                     {"Authorization": "DeepL-Auth-Key " + key, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(request, timeout=15) as response:
            xml = json.load(response)["translations"][0]["text"]
        return "".join(ET.fromstring(xml).itertext())
    except urllib.error.HTTPError as error:
        messages = {403: "Проверьте ключ DeepL.", 429: "DeepL занят. Повторите позже.",
                    456: "Исчерпан лимит ключа DeepL."}
        raise TranslationError(messages.get(error.code, f"DeepL вернул ошибку {error.code}.")) from error
    except (OSError, ValueError, KeyError, IndexError, ET.ParseError) as error:
        raise TranslationError("Ответ DeepL недоступен. Повторите запрос или выберите перевод на компьютере.") from error


def translate(text, target, online=False, key=""):
    if target not in EXPANSIONS or not text.strip() or len(text) > 4096:
        raise TranslationError("Проверьте текст и направление перевода.")
    words = EXPANSIONS[target]
    expanded = re.sub(r"\b(?:" + "|".join(words) + r")\b", lambda m: words[m[0].lower()], text, flags=re.I)
    result = (deepl(expanded, target, key) if online else offline(expanded, target)).strip()
    if not result or sorted(MARKER.findall(text)) != sorted(MARKER.findall(result)):
        raise TranslationError("Не удалось сохранить игровые ссылки. Попробуйте переформулировать сообщение.")
    return " ".join(result.splitlines())
