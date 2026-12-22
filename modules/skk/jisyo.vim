vim9script

# 辞書操作関係

import '../common/const.vim' as C
import '../common/util.vim' as U

export const prefix = '>'
export const tag_muhen = ';無変換'
const tag_history = ';入力履歴'
const tag_recent = ';変換履歴'
const tag_gairai = ';外来語'
const tag_fixed = ';入力修正'
const tag_sahen = ';サ変'
const tag_user = ';ユーザー辞書'
const tag_fuzzy = ';曖昧'
export const tag_kata = ';カタカナ'
export const tag_hank = ';半角ｶﾀｶﾅ' # <C-q>でいいけど…
export const tag_direct = ';直接入力'
export const tag_upper = ';大文字'
export const tag_lower = ';小文字'

var jisyo = {}
var recent = {}
var is_registering_user_jisyo = false
var history = {}
var last_input = ''

# アローが使えない関数への対応 {{{
const Tr = U.Tr
const Contains = U.Contains
const Split = U.Split
# }}}

# ユーティリティー {{{
def IconvTo(str: string, enc: string): string
  return (!str || !enc || enc ==# &enc) ? str : str->iconv(&enc, enc)
enddef

def IconvFrom(str: string, enc: string): string
  return (!str || !enc || enc ==# &enc) ? str : str->iconv(enc, &enc)
enddef

def StartsWith(str: string, expr: string): bool
  return str->strcharpart(0, expr->strchars()) ==# expr
enddef

def StartsWithAny(str: string, expr: list<string>): bool
  for e in expr
    if StartsWith(str, e)
      return true
    endif
  endfor
  return false
enddef

def GetPrefs(str: string): list<string>
  var prefs = [str]
  const hira = matchstr(str, '^[^a-z]\+')
  const tail = matchstr(str, '[a-z]\+$')
  if !!tail
    for key in keys(C.roman_table)
      if key->StartsWith(tail)
        prefs += [$'{hira}{C.roman_table[key]}']
      endif
    endfor
  endif
  return prefs
enddef

# 順番を保ったままuniqする
def Uniq(list: list<any>): list<any>
  var result = []
  for a in list
    if result->index(a) ==# -1
      result->add(a)
    endif
  endfor
  return result
enddef
# }}}

# 候補取得 {{{
# 辞書ファイルから指定の文字列+空白で始まる行を返す
def GetCandsFromJisyo(path: string, key: string): list<string>
  const j = ReadJisyo(path)
  const head = $'{key} '->IconvTo(j.enc)
  const max = len(j.lines) - 1
  if max < 0
    return []
  endif
  var limit = g:vim9skkp.search_limit
  var d = max
  var i = max / 2
  while !!limit
    limit -= 1
    const line = j.lines[i]
    if line->StartsWith(head)
      return line->IconvFrom(j.enc)->Split(' ')[1]->split('/')
    endif
    d = d / 2 + d % 2
    if d <= 1
      if !!limit
        # 残りの探索が奇数個だと取り漏らすので、あと1回だけ探索がんばる
        limit = 1
        d = 1
      else
        # もうだめ
        break
      endif
    endif
    i += line < head ? d : -d
    i = i < 0 ? 0 : max < i ? max : i
  endwhile
  return []
enddef

# 指定したテキスト(ほげ*ふが)に対して[語幹(ほげ), 送り仮名(ふが), 読み(ほげf)]を返す
export def ToJisyoKey(text: string): list<string>
  const [gokan, okuri] = text
    ->Split(g:vim9skkp.marker_okuri)
  const gokan_key = gokan
    ->Tr(C.kata_chars, C.hira_chars)
  const okuri_key = okuri
    ->Tr(C.kata_chars, C.hira_chars)
    ->substitute('^っ*', '', '')
    ->matchstr('^.')
  const yomi = $'{gokan_key}{C.okuri_table->get(okuri_key, '')}' # `ほげf`
  return [gokan, okuri, yomi]
enddef

# 指定したテキスト(ほげ*ふが)に対して[変換候補, 読み(ほげf), 送り仮名(ふが)]を返す
export def GetAllCands(text: string, src_roman: string = ''): list<any>
  if !text
    return [[], '', '']
  endif
  const [gokan, okuri, yomi] = ToJisyoKey(text)
  var cands = []
  if 0 < g:vim9skkp.recent_per_yomi
    cands += GetRecent(yomi, false)
      ->filter((k, v): bool => k < g:vim9skkp.recent_per_yomi)
  endif
  cands += GetCandsFromJisyo(g:vim9skkp.jisyo_user, yomi)
    ->map((k, v): string => $'{v}{tag_user}')
  for j in g:vim9skkp.jisyo
    cands += GetCandsFromJisyo(j, yomi)
  endfor
  cands = cands->Uniq()
  cands += GetAllCandsWithFix(text)
  cands += GetFuzzy(text)
  if !cands
    cands += GetSahen(gokan, okuri)
  endif
  cands += [$'{gokan}{tag_muhen}']
  cands += [$'{U.Tr(text, C.hira_chars, C.kata_chars)}{tag_kata}']
  cands += [$'{U.Tr(text, C.hira_chars, C.hankaku_chars)}{tag_hank}']
  if !!src_roman
    cands += [$'{src_roman->toupper()}{tag_upper}']
    cands += [$'{src_roman->tolower()}{tag_lower}']
    cands += [$'{src_roman}{tag_direct}']
  endif
  return [cands, yomi, okuri]
enddef
# }}}

# 変換補完 {{{
# 不要になったけど消すのもったいないな…
# 外来語判別
# NOTE: 参考
# https://www.bunka.go.jp/kokugo_nihongo/sisaku/joho/joho/kijun/naikaku/gairai
# def GetGairaigo(text: string): list<string>
#   if text =~# '[ゔーぱぴぷぺぽ]\|[いうくぐしじつとふ][ぁぃぇぉ]\|[てで][ぃぅ]\|ふゅ\|ちぇ'
#     return [U.Tr(text, C.hira_chars, C.kata_chars) .. tag_gairai]
#   else
#     return []
#   endif
# enddef

# 入力修正(`にゃ`→`んや`等の入力ミスをフォロー)
def GetAllCandsWithFix(text: string): list<string>
  const fixed_text = text
    ->substitute('.\@<=にゃ', 'んや', 'g')
    ->substitute('.\@<=にゅ', 'んゆ', 'g')
    ->substitute('.\@<=にょ', 'んよ', 'g')
  if fixed_text ==# text
    return []
  endif
  var [fixed, _, __] = GetAllCands(fixed_text)
  fixed[-1] = fixed[-1]->substitute(tag_muhen, tag_fixed, 'n')
  return fixed
enddef

# サ変
def GetSahen(gokan: string, okuri: string): list<string>
  if okuri !~# '^[さしすせ]'
    return []
  endif
  var [fixed, _, __] = GetAllCands(gokan)
  fixed->map((k, v): string => v->substitute(';.*', tag_sahen, ''))
  return fixed
enddef

# あいまい検索
def GetFuzzy(text: string): list<string>
  var cands = []
  for path in g:vim9skkp.jisyo_fuzzy
    var j = ReadJisyo(path)->SetupFuzzy()
    const matched = matchfuzzy(j.fuzzy->keys(), text, { limit: g:vim9skkp.fuzzy_limit })
    for k in matched
      cands += j.fuzzy[k]->copy()->map((_, v): string => k ==# text ? v : $'{v}{tag_fuzzy} {k}')
    endfor
  endfor
  return cands->uniq()
enddef

def SetupFuzzy(j: dict<any>): dict<any>
  if j->has_key('fuzzy')
    return j
  endif
  j.fuzzy = {}
  for line in j.lines
    if len(line) ==# 0 || line[0] ==# ';'
      continue
    endif
    var [k, v] = line->IconvFrom(j.enc)->Split(' ')
    j.fuzzy[k] = v->split('/')
  endfor
  return j
enddef
# }}}

# 辞書操作 {{{
export def ExpandPaths(paths: list<string>): list<string>
  var expanded = []
  for j in paths
    const [path, enc] = ToFullPathAndEncode(j)
    for p in path->split('\n')
      expanded += [$'{p}:{enc}']
    endfor
  endfor
  return expanded
enddef

def ToFullPathAndEncode(path: string): list<string>
  const m = path->matchlist('\(.\+\):\([a-zA-Z0-9-]*\)$')
  var p = ''
  var e = ''
  if !m
    p = path
    if path =~ '\.utf8$'
      e = 'UTF8'
    elseif path =~ '[\\/]SKK-JISYO\.[SLM]\+$'
      e = 'EUC-JP'
    endif
  else
    p = m[1]
    e = m[2]
  endif
  return [expand(p), e]
enddef

export def ReadJisyo(path: string, sort: bool = true): dict<any>
  # キャッシュ済み
  if jisyo->has_key(path)
    return jisyo[path]
  endif
  # 読み込んでスクリプトローカルにキャッシュする
  const [p, enc] = ToFullPathAndEncode(path)
  if filereadable(p)
    # iconvはWindowsですごく重いので、読み込み時には全体を変換しない
    # 検索時に検索対象の方の文字コードを辞書にあわせる
    if sort
      jisyo[path] = { lines: readfile(p)->sort(), enc: enc }
    else
      jisyo[path] = { lines: readfile(p), enc: enc }
    endif
  else
    # NOTE:
    #   後から辞書ファイルを置かれた場合は
    #   ユーザーに`:Vim9skkpReloadJisyo`してもらう
    jisyo[path] = { lines: [], enc: enc }
  endif
  return jisyo[path]
enddef

def WriteJisyo(lines: list<string>, path: string, flags: string = '')
  const [p, _] = ToFullPathAndEncode(path)
  if writefile(lines, p, flags) ==# -1
    echoe 'Failed to write {b}.'
  endif
enddef

export def AddUserWord(key: string, value: string): bool
  var j = ReadJisyo(g:vim9skkp.jisyo_user)
  const newline = $'{key} /{value}/'->IconvTo(j.enc)
  if index(j.lines, newline) !=# -1
    return false
  endif
  AddCand(g:vim9skkp.jisyo_user, key, value)
  WriteJisyo(j.lines, g:vim9skkp.jisyo_user)
  return true
enddef

def ExcludeCand(cands: list<string>, cand: string): list<string>
  return cands->filter((i, vv) => vv->split(';')[0] !=# cand)
enddef

export def DeleteCand(cands: list<string>, cand: string): list<string>
  const c = cand->split(';')[0]
  if !c
    return cands
  endif
  recent.lines = ReadRecent()->DeleteCandFromJisyo(c)
  SetSaveRecent()
  if jisyo->has_key(g:vim9skkp.jisyo_user)
    jisyo[g:vim9skkp.jisyo_user].lines =
      ReadJisyo(g:vim9skkp.jisyo_user)->DeleteCandFromJisyo(c)
    WriteJisyo(jisyo[g:vim9skkp.jisyo_user].lines, g:vim9skkp.jisyo_user)
  endif
  return cands->ExcludeCand(c)
enddef

def DeleteCandFromJisyo(j: any, cand: string): list<string>
  const e = cand->IconvTo(j.enc)
  const w = $'/{e}/'
  const w2 = $'/{e};'
  var newlines = []
  for line in j.lines
    if line->stridx(w) !=# -1 || line->stridx(w2) !=# -1
      var [k, v] = line->IconvFrom(j.enc)->Split(' ')
      const excluded  = v->split('/')->ExcludeCand(cand)
      if !!excluded
        newlines += [$'{k} /{excluded}/'->IconvTo(j.enc)]
      endif
    else
      newlines += [line]
    endif
  endfor
  return newlines
enddef

def AddCand(jisyo_path: string, before: string, after: string): dict<any>
  # 新規に追加する行
  const afters = GetCandsFromJisyo(jisyo_path, before)
    ->insert(after)
    ->Uniq()
    ->join('/')
  # 送り仮名を考慮
  const [_, __, yomi] = ToJisyoKey(before)
  # 既存の行を削除してから先頭に追加する
  var j = ReadJisyo(jisyo_path)
  for k in before !=# yomi ? [before, yomi] : [before]
    const head = $'{k} '->IconvTo(j.enc)
    j.lines
      ->filter((_, v) => !v->StartsWith(head))
      ->insert($'{k} /{afters}/'->IconvTo(j.enc))
  endfor
  silent! j.lines->remove(g:vim9skkp.recent_limit, -1) # TODO
  if (jisyo_path ==# g:vim9skkp.jisyo_recent)
    # 変換履歴はソートしない
    jisyo[jisyo_path] = {lines: j.lines, enc: j.enc }
  else
    # 候補探索用の辞書はソート済のものをセットする
    jisyo[jisyo_path] = {
      lines: j.lines->copy()->sort(),
      enc: j.enc,
    }
  endif
  return jisyo[jisyo_path]
enddef
# }}}

# 変換履歴と入力履歴 {{{
def ReadRecent(): dict<any>
  if empty(recent)
    # 変換履歴は良く参照するので個別の変数に入れておく
    recent = ReadJisyo(g:vim9skkp.jisyo_recent, false)
  endif
  return recent
enddef

def SaveRecent()
  var lines = ReadRecent().lines
  if !!lines
    WriteJisyo(lines, g:vim9skkp.jisyo_recent)
  endif
enddef

def SetSaveRecent()
  augroup vim9skkp-recent
    au! VimLeavePre * SaveRecent()
  augroup END
enddef

export def AddRecent(_before: string, _after: string)
  if !_after || _after =~ $'{tag_history}$'
    return
  endif
  const [before, after] = _after =~ $'{tag_recent} .\+'
    ? FromRecentCand(_after)
    : [_before, _after->substitute(';.*', '', '')]
  recent = AddCand(g:vim9skkp.jisyo_recent, before, after)
  SetSaveRecent()
enddef

def GetRecent(text: string, startsWith: bool): list<string>
  if !text
    return []
  endif
  const j = ReadRecent()
  const prefs = GetPrefs(text)
    ->map((_, v) => v->IconvTo(j.enc) .. (startsWith ? '' : ' '))
  var cands = []
  # 変換履歴はソートしないので、上からコツコツ探索する
  for l in j.lines
    if l->StartsWithAny(prefs)
      const kv = l->IconvFrom(j.enc)->Split(' ')
      cands += kv[1]
        ->split('/')
        ->map((k, v): string => ToRecentCand(v, kv[0]))
    endif
  endfor
  return cands
enddef

def ToRecentCand(cand: string, yomi: string): string
  const okuri = yomi->Split(g:vim9skkp.marker_okuri)[1]
  return $'{cand}{okuri}{tag_recent} {yomi}'
enddef

def FromRecentCand(_cand: string): list<string>
  const yomi = _cand->substitute($'^.*{tag_recent} ', '', '')
  const okuri = _cand->Split(g:vim9skkp.marker_okuri)[1]
  const cand = _cand->substitute($'{okuri}{tag_recent} .*$', '', '')
  return [yomi, cand]
enddef

export def AddHistory(next_word: string)
  if !!last_input && !!next_word
    history[last_input] = history
      ->get(last_input, [])
      ->insert(next_word)
      ->Uniq()
  endif
  last_input = next_word
enddef

export def ReadyHistory()
  last_input = ''
enddef

export def GetHistory(text: string = ''): list<string>
  if history->has_key(last_input)
    const prefs = GetPrefs(text)
    return history[last_input]
      ->filter((k, v) => !text || v->StartsWithAny(prefs))
      ->copy() # NOTE: ここでcopyをしとかないと候補が増殖する
      ->map((k, v) => $'{v}{tag_history}')
  else
    return []
  endif
enddef

export def GetPredict(text: string): list<string>
  # アルファベット一文字で予測を表示してしまうとショートカットが優先され
  # zで初まる全角記号などが入力できないことがある
  if text =~# '^[a-z]$'
    return []
  endif
  return (GetHistory(text) + GetRecent(text, true))->Uniq()
enddef
# }}}

# その他 {{{
export def ClearCache()
  jisyo = {}
  recent = {}
enddef
# }}}

