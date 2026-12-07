import json
import os
import re
import unicodedata

from paths import hanzi_detail_path


RECORD_START = re.compile(r'^\s*\{\s*"char"\s*:\s*"(.)"')
SINGLE_HANZI = re.compile(r'[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]')


def is_hanzi(char: str) -> bool:
    return char == '〇' or unicodedata.name(char, '').startswith((
        'CJK UNIFIED IDEOGRAPH-', 'CJK COMPATIBILITY IDEOGRAPH-',
    ))


class ChineseDictionaryEngine(object):

    def __init__(self, cache_dir=None, timeout: int = 10):
        if cache_dir is None:
            cache_dir = os.path.dirname(hanzi_detail_path())
        self.cache_dir = cache_dir
        self.name = 'hanzi'
        self.detail_path = os.path.join(self.cache_dir, 'char_detail.json')

    def is_available(self):
        return os.path.exists(self.detail_path) and os.path.getsize(self.detail_path) > 0

    def _find_records(self, word: str):
        pending = set(word)
        records = {}
        with open(self.detail_path, 'r', encoding='utf-8') as f:
            for line in f:
                match = RECORD_START.match(line)
                if not match or match[1] not in pending:
                    continue
                char = match[1]
                try:
                    records[char] = json.loads(line.rstrip().rstrip(','))
                except json.JSONDecodeError:
                    continue
                pending.remove(char)
                if not pending:
                    break
        return records

    def _format_phonetic(self, detail_record):
        readings = [
            pronunciation['pinyin']
            for pronunciation in detail_record.get('pronunciations', [])
            if pronunciation.get('pinyin')
        ]
        return ' / '.join(dict.fromkeys(readings))

    def _format_translation(self, detail_record):
        if not detail_record:
            return ''

        parts = []
        seen_parts = set()
        for pronunciation in detail_record.get('pronunciations', []):
            explanation_texts = []
            for explanation in pronunciation.get('explanations', []):
                for text in self._collect_explanation_texts(explanation):
                    if text not in seen_parts:
                        explanation_texts.append(text)
                        seen_parts.add(text)
                if len(explanation_texts) >= 3:
                    break
            if not explanation_texts:
                continue
            parts.append('；'.join(explanation_texts))
            if len(parts) >= 3:
                break
        return '\n'.join(parts)

    def _collect_explanation_texts(self, explanation):
        texts = []

        content = (explanation.get('content') or '').strip()
        if content:
            texts.append(content)

        texts.extend(self._format_explanation_fallback(explanation))
        return texts

    def _format_explanation_fallback(self, explanation):
        fallback_texts = []

        simplified = (explanation.get('simplified') or '').strip()
        if simplified:
            fallback_texts.append('简体: {}'.format(simplified))

        variant = (explanation.get('variant') or '').strip()
        if variant:
            fallback_texts.append('异体: {}'.format(variant))

        traditional = self._normalize_text_list(explanation.get('traditional'))
        if traditional:
            fallback_texts.append('繁体: {}'.format(traditional))

        modern = self._normalize_text_list(explanation.get('modern'))
        if modern:
            fallback_texts.append('今字: {}'.format(modern))

        same = (explanation.get('same') or '').strip()
        if same:
            fallback_texts.append('同“{}”'.format(same))

        return fallback_texts

    def _normalize_text_list(self, value):
        if isinstance(value, list):
            return '、'.join(item.strip() for item in value if isinstance(item, str) and item.strip())
        return (value or '').strip()

    def _format_definition(self, detail_record):
        meta = []
        words = []
        if detail_record:
            for pronunciation in detail_record.get('pronunciations', []):
                for explanation in pronunciation.get('explanations', []):
                    for word in explanation.get('words', []):
                        text = (word.get('word') or '').strip()
                        if text:
                            words.append(text)
                        if len(words) >= 6:
                            break
                    if len(words) >= 6:
                        break
                if len(words) >= 6:
                    break
        if words:
            meta.append('组词: {}'.format('、'.join(words)))

        return '\n'.join(meta)

    def query(self, word: str):
        if not word or not self.is_available():
            return None
        if len(word) == 1:
            if not SINGLE_HANZI.fullmatch(word):
                return None
        elif not all(is_hanzi(char) for char in word):
            return None

        records = self._find_records(word)
        result = {
            'word': word,
            'translation': '',
            'definition': '',
            'phonetic': '',
            'exchange': '',
            'engine': self.name,
        }
        if len(word) > 1:
            phonetics = {char: self._format_phonetic(record) for char, record in records.items()}
            result['pinyin'] = [{'char': char, 'phonetic': phonetics.get(char, '')} for char in word]
            return result

        detail_record = records.get(word)
        if not detail_record:
            return None
        result['phonetic'] = self._format_phonetic(detail_record)
        result['translation'] = self._format_translation(detail_record)
        result['definition'] = self._format_definition(detail_record)
        return result


def create_engine():
    return ChineseDictionaryEngine()
