/**
 * services/SourceHighlighter.ets — 源码语法高亮的通用正则实现，对齐 iOS `SourceHighlighter`
 * （`TVBox/ViewControllers/FileViewerControllers.swift:593-807`）。
 *
 * 与 iOS 的差异只在「输出形态」：iOS 往 NSAttributedString 上按区间刷色，ArkTS 没有可变富文本，
 * 所以这里先算出「每个字符属于哪种 token」，再把连续同色的字符合并成 token 列表交给 UI 拼 Span。
 * **上色顺序与 iOS 完全一致**（注释 → 字符串 → 指令 → 标签 → 数字 → 类型 → 函数 → 标注词 → 关键词），
 * 后刷的覆盖先刷的，所以 `if (x)` 里的 `if` 仍是关键词色。
 *
 * 不依赖任何第三方库，也不特判内容源；认不出扩展名就返回 null，由调用方按纯文本渲染。
 */

/** 语言特征，对齐 iOS `SourceHighlighter.Lang`。 */
class Lang {
  lineComment: string = '';
  blockComments: string[] = [];
  keywords: string[] = [];
  /** 关键词大小写不敏感（sql）。 */
  keywordCI: boolean = false;
  /** """ / ''' 三引号字符串（python/swift）。 */
  tripleStrings: boolean = false;
  /** 反引号字符串（go）。 */
  backtickStrings: boolean = false;
  /** C 家族 #include/#define 等预处理指令。 */
  preprocessor: boolean = false;
  /** HTML/XML 标签名。 */
  htmlTags: boolean = false;
  /** @State/@property/@Override 等标注词。 */
  atWords: boolean = false;
}

export enum HighlightKind { Plain, Comment, StringLit, Keyword, Number, Type, Function, Tag, Directive }

/** 一段同样颜色的文本。 */
export class HighlightToken {
  text: string = '';
  kind: HighlightKind = HighlightKind.Plain;

  constructor(text: string, kind: HighlightKind) {
    this.text = text;
    this.kind = kind;
  }
}

/** 一个匹配区间（半开区间 [start, end)），对应 iOS 的 NSRange。 */
class Span {
  start: number = 0;
  end: number = 0;

  constructor(start: number, end: number) {
    this.start = start;
    this.end = end;
  }

  /** 对齐 NSLocationInRange：只看起点是否落在区间内。 */
  containsLocation(location: number): boolean {
    return location >= this.start && location < this.end;
  }

  intersects(other: Span): boolean {
    return this.start < other.end && other.start < this.end;
  }
}

export class SourceHighlighter {
  /**
   * 超过该长度只等宽不加亮，避免卡顿（对齐 iOS `highlight` 里的 `code.count <= 300_000`）。
   * 阅读器按字符数渲染，30 万字符已是几 MB 源码，上色收益低于卡顿代价。
   */
  static readonly MAX_HIGHLIGHT_CHARS: number = 300000;

  /** token 数上限：正则命中最坏情况会碎成几十万段，超了就退回纯文本，宁可不上色也不卡 UI。 */
  private static readonly MAX_TOKENS: number = 20000;

  // 配色（白底可读，GitHub 亮色主题，与 iOS 逐值一致）。
  private static readonly COMMENT_COLOR: string = '#6A737D';
  private static readonly STRING_COLOR: string = '#032F62';
  private static readonly KEYWORD_COLOR: string = '#D73A49';
  private static readonly NUMBER_COLOR: string = '#005CC5';
  private static readonly TYPE_COLOR: string = '#6F42C1';
  private static readonly FUNCTION_COLOR: string = '#005CC5';
  private static readonly TAG_COLOR: string = '#22863A';
  private static readonly DIRECTIVE_COLOR: string = '#B31D28';

  static colorOf(kind: HighlightKind): string {
    switch (kind) {
      case HighlightKind.Comment: return SourceHighlighter.COMMENT_COLOR;
      case HighlightKind.StringLit: return SourceHighlighter.STRING_COLOR;
      case HighlightKind.Keyword: return SourceHighlighter.KEYWORD_COLOR;
      case HighlightKind.Number: return SourceHighlighter.NUMBER_COLOR;
      case HighlightKind.Type: return SourceHighlighter.TYPE_COLOR;
      case HighlightKind.Function: return SourceHighlighter.FUNCTION_COLOR;
      case HighlightKind.Tag: return SourceHighlighter.TAG_COLOR;
      case HighlightKind.Directive: return SourceHighlighter.DIRECTIVE_COLOR;
      default: return '#000000';
    }
  }

  /** 该扩展名是否有高亮规则。UI 可用它决定要不要给「纯文本/高亮」的提示。 */
  static isSupported(ext: string): boolean {
    return SourceHighlighter.langForExt(ext) !== null;
  }

  /**
   * 生成着色 token 列表。返回 null 表示「不要高亮」（扩展名不识别 / 空内容 / 超长 / token 过碎），
   * 调用方按纯黑等宽渲染即可 —— 与 iOS 的 guard 分支行为一致。
   */
  static highlight(code: string, ext: string): HighlightToken[] | null {
    if (code.length === 0 || code.length > SourceHighlighter.MAX_HIGHLIGHT_CHARS) {
      return null;
    }
    const lang: Lang | null = SourceHighlighter.langForExt(ext);
    if (lang === null) {
      return null;
    }

    // 0 = 普通文本，其余为 HighlightKind 的取值。
    const kinds: Uint8Array = new Uint8Array(code.length);

    // 1) 收集注释与字符串区间，再互相过滤（与 iOS 同一套规则）：
    //    - 起点在字符串里的注释作废（如 "http://x" 里的 //，否则会把行尾代码当注释）
    //    - 起点在注释里的字符串作废（如 // 注释 "引号"）
    let commentRanges: Span[] = [];
    let stringRanges: Span[] = [];
    if (lang.lineComment.length > 0) {
      commentRanges = commentRanges.concat(SourceHighlighter.spans(lang.lineComment, 'g', code));
    }
    for (const block of lang.blockComments) {
      commentRanges = commentRanges.concat(SourceHighlighter.spans(block, 'g', code));
    }
    const stringPatterns: string[] = [];
    if (lang.tripleStrings) {
      stringPatterns.push('"""[\\s\\S]*?"""');
      stringPatterns.push("'''[\\s\\S]*?'''");
    }
    if (lang.backtickStrings) {
      stringPatterns.push('`[^`\\n]*`');
    }
    stringPatterns.push('"(?:[^"\\\\\\n]|\\\\.)*"');
    stringPatterns.push("'(?:[^'\\\\\\n]|\\\\.)*'");
    for (const pattern of stringPatterns) {
      stringRanges = stringRanges.concat(SourceHighlighter.spans(pattern, 'g', code));
    }

    commentRanges = commentRanges.filter((c: Span): boolean =>
      !stringRanges.some((s: Span): boolean => s.containsLocation(c.start)));
    stringRanges = stringRanges.filter((s: Span): boolean =>
      !commentRanges.some((c: Span): boolean => c.containsLocation(s.start)));
    commentRanges = SourceHighlighter.pruneContained(commentRanges);
    stringRanges = SourceHighlighter.pruneContained(stringRanges);

    SourceHighlighter.paint(kinds, commentRanges, HighlightKind.Comment);
    SourceHighlighter.paint(kinds, stringRanges, HighlightKind.StringLit);

    // 2) 指令/标签/数字/类型/函数/标注词/关键词：跳过注释与字符串区间。
    const excluded: Span[] = commentRanges.concat(stringRanges);
    if (lang.preprocessor) {
      SourceHighlighter.paintMatches(kinds, '(?m)^\\s*#\\s*\\w+', 'gm', code,
        HighlightKind.Directive, excluded);
    }
    if (lang.htmlTags) {
      SourceHighlighter.paintMatches(kinds, '</?[a-zA-Z][\\w-]*', 'g', code,
        HighlightKind.Tag, excluded);
    }
    SourceHighlighter.paintMatches(kinds,
      '\\b(?:0[xX][0-9a-fA-F]+|0[bB][01]+|\\d[\\d_]*(?:\\.\\d[\\d_]*)?(?:[eE][+-]?\\d+)?)\\b', 'g', code,
      HighlightKind.Number, excluded);
    SourceHighlighter.paintMatches(kinds, '\\b[A-Z][A-Za-z0-9_]*\\b', 'g', code,
      HighlightKind.Type, excluded);
    SourceHighlighter.paintMatches(kinds, '\\b[a-zA-Z_][A-Za-z0-9_]*\\s*(?=\\()', 'g', code,
      HighlightKind.Function, excluded);
    if (lang.atWords) {
      SourceHighlighter.paintMatches(kinds, '@[a-zA-Z_]\\w*', 'g', code,
        HighlightKind.Keyword, excluded);
    }
    if (lang.keywords.length > 0) {
      // 关键词最后刷 → 优先级最高。JS 不支持内联 (?i)，大小写不敏感改用 'gi' 标志。
      const sorted: string[] = lang.keywords.slice().sort();
      const pattern: string = `\\b(?:${sorted.join('|')})\\b`;
      const flags: string = lang.keywordCI ? 'gi' : 'g';
      SourceHighlighter.paintMatches(kinds, pattern, flags, code, HighlightKind.Keyword, excluded);
    }

    return SourceHighlighter.tokensOf(code, kinds);
  }

  // MARK: - 上色

  private static paint(kinds: Uint8Array, ranges: Span[], kind: HighlightKind): void {
    for (const range of ranges) {
      const end: number = Math.min(range.end, kinds.length);
      for (let i = Math.max(0, range.start); i < end; i++) {
        kinds[i] = kind;
      }
    }
  }

  /** 与注释/字符串相交的命中直接丢弃（对齐 iOS `colorMatch` 的 excluded 判定）。 */
  private static paintMatches(kinds: Uint8Array, pattern: string, flags: string, code: string,
    kind: HighlightKind, excluded: Span[]): void {
    const matches: Span[] = SourceHighlighter.spans(pattern, flags, code);
    for (const match of matches) {
      if (excluded.some((e: Span): boolean => match.intersects(e))) {
        continue;
      }
      SourceHighlighter.paint(kinds, [match], kind);
    }
  }

  /** 把逐字符的 kind 合并成连续同色的 token；过碎则返回 null 让调用方退回纯文本。 */
  private static tokensOf(code: string, kinds: Uint8Array): HighlightToken[] | null {
    const out: HighlightToken[] = [];
    let runStart: number = 0;
    for (let i = 1; i <= kinds.length; i++) {
      if (i === kinds.length || kinds[i] !== kinds[runStart]) {
        out.push(new HighlightToken(code.substring(runStart, i), kinds[runStart] as HighlightKind));
        if (out.length > SourceHighlighter.MAX_TOKENS) {
          return null;
        }
        runStart = i;
      }
    }
    return out.length > 0 ? out : null;
  }

  // MARK: - 匹配工具（对齐 iOS match / pruneContained）

  private static spans(pattern: string, flags: string, code: string): Span[] {
    const out: Span[] = [];
    let re: RegExp;
    try {
      re = new RegExp(pattern, flags);
    } catch (_error) {
      return out;
    }
    let match: RegExpExecArray | null = re.exec(code);
    while (match !== null) {
      out.push(new Span(match.index, match.index + match[0].length));
      if (match[0].length === 0) {
        re.lastIndex = re.lastIndex + 1;
      }
      match = re.exec(code);
    }
    return out;
  }

  /** 去掉起点落在其它已保留区间内的重叠片段（按起点排序，落在已有区间内就跳过）。 */
  private static pruneContained(ranges: Span[]): Span[] {
    const out: Span[] = [];
    const sorted: Span[] = ranges.slice().sort((a: Span, b: Span): number => a.start - b.start);
    for (const range of sorted) {
      if (!out.some((kept: Span): boolean => kept.containsLocation(range.start))) {
        out.push(range);
      }
    }
    return out;
  }

  // MARK: - 按扩展名选规则（对齐 iOS lang(forExt:)）

  private static langForExt(ext: string): Lang | null {
    const e: string = ext.toLowerCase().replace('.', '');
    const cLine: string = '//[^\\n]*';
    const cBlock: string = '/\\*[\\s\\S]*?\\*/';
    const htmlBlock: string = '<!--[\\s\\S]*?-->';
    const lang: Lang = new Lang();
    switch (e) {
      case 'c':
      case 'h':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kC;
        lang.preprocessor = true;
        return lang;
      case 'cpp':
      case 'cc':
      case 'cxx':
      case 'hpp':
      case 'hxx':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kCpp;
        lang.preprocessor = true;
        return lang;
      case 'java':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kJava;
        lang.atWords = true;
        return lang;
      case 'swift':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kSwift;
        lang.tripleStrings = true;
        lang.atWords = true;
        return lang;
      case 'm':
      case 'mm':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kObjC;
        lang.atWords = true;
        return lang;
      case 'js':
      case 'mjs':
      case 'cjs':
      case 'ts':
      case 'jsx':
      case 'tsx':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kJsTs;
        return lang;
      case 'css':
        lang.blockComments = [cBlock];
        return lang;
      case 'json':
        lang.keywords = ['true', 'false', 'null'];
        return lang;
      case 'py':
        lang.lineComment = '#[^\\n]*';
        lang.keywords = SourceHighlighter.kPython;
        lang.tripleStrings = true;
        lang.atWords = true;
        return lang;
      case 'sh':
      case 'bash':
      case 'zsh':
        lang.lineComment = '#[^\\n]*';
        lang.keywords = SourceHighlighter.kShell;
        return lang;
      case 'rb':
        lang.lineComment = '#[^\\n]*';
        lang.keywords = SourceHighlighter.kRuby;
        return lang;
      case 'go':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kGo;
        lang.backtickStrings = true;
        return lang;
      case 'rs':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kRust;
        return lang;
      case 'kt':
      case 'kts':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kKotlin;
        return lang;
      case 'html':
      case 'htm':
      case 'xhtml':
      case 'xml':
      case 'plist':
      case 'svg':
      case 'nfo':
        lang.blockComments = [htmlBlock];
        lang.htmlTags = true;
        return lang;
      case 'yml':
      case 'yaml':
        lang.lineComment = '#[^\\n]*';
        lang.keywords = SourceHighlighter.kYaml;
        return lang;
      case 'sql':
        lang.lineComment = '--[^\\n]*';
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kSql;
        lang.keywordCI = true;
        return lang;
      case 'lua':
        lang.lineComment = '--[^\\n]*';
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kLua;
        return lang;
      case 'r':
        lang.lineComment = '#[^\\n]*';
        lang.keywords = SourceHighlighter.kR;
        return lang;
      case 'dart':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kDart;
        return lang;
      case 'scala':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kScala;
        return lang;
      case 'groovy':
      case 'gradle':
        lang.lineComment = cLine;
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kGroovy;
        return lang;
      case 'php':
        lang.lineComment = '(?://|#)[^\\n]*';
        lang.blockComments = [cBlock];
        lang.keywords = SourceHighlighter.kPhp;
        return lang;
      case 'pl':
        lang.lineComment = '#[^\\n]*';
        lang.keywords = SourceHighlighter.kPerl;
        return lang;
      default:
        return null;
    }
  }

  // MARK: - 各语言关键词（逐值对齐 iOS）

  private static readonly kC: string[] = ['auto', 'break', 'case', 'char', 'const', 'continue', 'default',
    'do', 'double', 'else', 'enum', 'extern', 'float', 'for', 'goto', 'if', 'inline', 'int', 'long',
    'register', 'restrict', 'return', 'short', 'signed', 'sizeof', 'static', 'struct', 'switch', 'typedef',
    'union', 'unsigned', 'void', 'volatile', 'while'];
  private static readonly kCpp: string[] = SourceHighlighter.kC.concat(['class', 'namespace', 'template',
    'typename', 'public', 'private', 'protected', 'virtual', 'operator', 'new', 'delete', 'this', 'friend',
    'using', 'throw', 'try', 'catch', 'constexpr', 'const_cast', 'static_cast', 'dynamic_cast',
    'reinterpret_cast', 'explicit', 'noexcept', 'override', 'final', 'mutable', 'nullptr', 'bool', 'true',
    'false', 'decltype', 'alignas', 'alignof', 'and', 'or', 'not']);
  private static readonly kJava: string[] = ['abstract', 'assert', 'boolean', 'break', 'byte', 'case', 'catch',
    'char', 'class', 'const', 'continue', 'default', 'do', 'double', 'else', 'enum', 'extends', 'final',
    'finally', 'float', 'for', 'goto', 'if', 'implements', 'import', 'instanceof', 'int', 'interface', 'long',
    'native', 'new', 'package', 'private', 'protected', 'public', 'return', 'short', 'static', 'strictfp',
    'super', 'switch', 'synchronized', 'this', 'throw', 'throws', 'transient', 'try', 'void', 'volatile',
    'while', 'true', 'false', 'null', 'var', 'record', 'sealed', 'permits', 'yield'];
  private static readonly kSwift: string[] = ['import', 'let', 'var', 'func', 'class', 'struct', 'enum',
    'protocol', 'extension', 'public', 'private', 'internal', 'fileprivate', 'open', 'final', 'override',
    'static', 'mutating', 'init', 'deinit', 'if', 'else', 'guard', 'switch', 'case', 'default', 'for', 'while',
    'repeat', 'do', 'in', 'is', 'as', 'return', 'break', 'continue', 'fallthrough', 'defer', 'where',
    'typealias', 'associatedtype', 'subscript', 'operator', 'precedencegroup', 'some', 'any', 'self', 'super',
    'nil', 'true', 'false', 'throws', 'try', 'catch', 'rethrows', 'async', 'await', 'actor', 'weak', 'unowned',
    'lazy', 'inout', 'nonisolated', 'main', 'required', 'convenience'];
  private static readonly kObjC: string[] = ['import', 'include', 'interface', 'implementation', 'protocol',
    'end', 'class', 'property', 'synthesize', 'dynamic', 'selector', 'self', 'super', 'nil', 'YES', 'NO',
    'BOOL', 'int', 'float', 'double', 'long', 'short', 'char', 'void', 'signed', 'unsigned', 'const', 'static',
    'extern', 'volatile', 'typedef', 'return', 'if', 'else', 'switch', 'case', 'default', 'for', 'while', 'do',
    'break', 'continue', 'goto', 'sizeof', 'in', 'out', 'inout', 'bycopy', 'byref', 'oneway', 'readonly',
    'readwrite', 'assign', 'retain', 'copy', 'atomic', 'nonatomic', 'strong', 'weak', 'nullable', 'nonnull',
    'null_resettable', 'instancetype', 'id', 'isa'];
  private static readonly kJsTs: string[] = ['var', 'let', 'const', 'function', 'class', 'interface', 'type',
    'enum', 'extends', 'implements', 'import', 'export', 'default', 'return', 'if', 'else', 'switch', 'case',
    'break', 'continue', 'for', 'while', 'do', 'in', 'of', 'new', 'delete', 'typeof', 'instanceof', 'void',
    'null', 'undefined', 'true', 'false', 'this', 'super', 'static', 'get', 'set', 'async', 'await', 'yield',
    'try', 'catch', 'finally', 'throw', 'public', 'private', 'protected', 'readonly', 'abstract', 'as', 'is',
    'keyof', 'namespace', 'module', 'declare', 'from', 'global', 'debugger', 'with', 'using'];
  private static readonly kPython: string[] = ['False', 'None', 'True', 'and', 'as', 'assert', 'async', 'await',
    'break', 'class', 'continue', 'def', 'del', 'elif', 'else', 'except', 'finally', 'for', 'from', 'global',
    'if', 'import', 'in', 'is', 'lambda', 'nonlocal', 'not', 'or', 'pass', 'raise', 'return', 'try', 'while',
    'with', 'yield', 'match', 'case'];
  private static readonly kShell: string[] = ['if', 'then', 'else', 'elif', 'fi', 'for', 'while', 'until', 'do',
    'done', 'case', 'esac', 'in', 'function', 'return', 'exit', 'export', 'local', 'readonly', 'set', 'unset',
    'shift', 'trap', 'source', 'echo', 'printf', 'true', 'false', 'test', 'declare', 'typeset', 'select'];
  private static readonly kRuby: string[] = ['alias', 'and', 'begin', 'break', 'case', 'class', 'def', 'defined',
    'do', 'else', 'elsif', 'end', 'ensure', 'false', 'for', 'if', 'in', 'module', 'next', 'nil', 'not', 'or',
    'redo', 'rescue', 'retry', 'return', 'self', 'super', 'then', 'true', 'undef', 'unless', 'until', 'when',
    'while', 'yield', 'require', 'require_relative', 'include', 'extend', 'prepend', 'private', 'public',
    'protected', 'lambda', 'proc', 'raise', 'throw', 'catch', 'attr_accessor', 'attr_reader', 'attr_writer'];
  private static readonly kGo: string[] = ['break', 'default', 'func', 'interface', 'select', 'case', 'defer',
    'go', 'map', 'struct', 'chan', 'else', 'goto', 'package', 'switch', 'const', 'fallthrough', 'if', 'range',
    'type', 'continue', 'for', 'import', 'return', 'var', 'nil', 'true', 'false', 'int', 'string', 'bool',
    'error', 'iota', 'append', 'make', 'len', 'cap', 'new', 'panic', 'recover'];
  private static readonly kRust: string[] = ['as', 'break', 'const', 'continue', 'crate', 'else', 'enum',
    'extern', 'false', 'fn', 'for', 'if', 'impl', 'in', 'let', 'loop', 'match', 'mod', 'move', 'mut', 'pub',
    'ref', 'return', 'self', 'Self', 'static', 'struct', 'super', 'trait', 'true', 'type', 'unsafe', 'use',
    'where', 'while', 'async', 'await', 'dyn', 'macro_rules'];
  private static readonly kKotlin: string[] = ['as', 'break', 'class', 'continue', 'do', 'else', 'false', 'for',
    'fun', 'if', 'in', 'interface', 'is', 'null', 'object', 'package', 'return', 'super', 'this', 'throw',
    'true', 'try', 'typealias', 'typeof', 'val', 'var', 'when', 'while', 'by', 'catch', 'constructor', 'field',
    'file', 'finally', 'get', 'import', 'init', 'set', 'where', 'internal', 'public', 'private', 'protected',
    'abstract', 'final', 'open', 'override', 'vararg', 'companion', 'const', 'crossinline', 'data', 'enum',
    'expect', 'actual', 'external', 'infix', 'inline', 'inner', 'lateinit', 'noinline', 'operator', 'out',
    'reified', 'sealed', 'suspend', 'tailrec'];
  private static readonly kYaml: string[] = ['true', 'false', 'null', 'yes', 'no', 'on', 'off', 'True', 'False',
    'None', 'NULL'];
  private static readonly kSql: string[] = ['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'FROM', 'WHERE', 'AND', 'OR',
    'NOT', 'NULL', 'JOIN', 'INNER', 'LEFT', 'RIGHT', 'FULL', 'OUTER', 'CROSS', 'ON', 'GROUP', 'BY', 'ORDER',
    'HAVING', 'LIMIT', 'OFFSET', 'AS', 'DISTINCT', 'CREATE', 'TABLE', 'DATABASE', 'INDEX', 'VIEW', 'PROCEDURE',
    'FUNCTION', 'TRIGGER', 'ALTER', 'DROP', 'ADD', 'COLUMN', 'PRIMARY', 'KEY', 'FOREIGN', 'REFERENCES',
    'CONSTRAINT', 'UNIQUE', 'DEFAULT', 'CHECK', 'INTO', 'VALUES', 'SET', 'UNION', 'ALL', 'IN', 'EXISTS',
    'BETWEEN', 'LIKE', 'IS', 'ASC', 'DESC', 'BEGIN', 'COMMIT', 'ROLLBACK', 'TRANSACTION', 'CAST', 'CASE',
    'WHEN', 'THEN', 'ELSE', 'END', 'INT', 'INTEGER', 'VARCHAR', 'TEXT', 'BOOLEAN', 'FLOAT', 'DOUBLE', 'DATE',
    'TIME', 'TIMESTAMP', 'WITH', 'RECURSIVE'];
  private static readonly kLua: string[] = ['and', 'break', 'do', 'else', 'elseif', 'end', 'false', 'for',
    'function', 'goto', 'if', 'in', 'local', 'nil', 'not', 'or', 'repeat', 'return', 'then', 'true', 'until',
    'while'];
  private static readonly kR: string[] = ['if', 'else', 'for', 'while', 'repeat', 'function', 'return', 'break',
    'next', 'in', 'TRUE', 'FALSE', 'NULL', 'Inf', 'NaN', 'NA', 'NA_integer_', 'NA_real_', 'NA_character_',
    'NA_complex_', 'library', 'require', 'source', 'setwd', 'install.packages'];
  private static readonly kDart: string[] = ['abstract', 'as', 'assert', 'async', 'await', 'break', 'case',
    'catch', 'class', 'const', 'continue', 'covariant', 'default', 'deferred', 'do', 'dynamic', 'else', 'enum',
    'export', 'extends', 'extension', 'external', 'factory', 'false', 'final', 'finally', 'for', 'get', 'hide',
    'if', 'implements', 'import', 'in', 'interface', 'is', 'late', 'library', 'mixin', 'new', 'null', 'on',
    'operator', 'part', 'required', 'rethrow', 'return', 'set', 'show', 'static', 'super', 'switch', 'sync',
    'this', 'throw', 'true', 'try', 'typedef', 'var', 'void', 'while', 'with', 'yield'];
  private static readonly kScala: string[] = ['abstract', 'case', 'catch', 'class', 'def', 'do', 'else',
    'extends', 'false', 'final', 'finally', 'for', 'forSome', 'if', 'implicit', 'import', 'lazy', 'match',
    'new', 'null', 'object', 'override', 'package', 'private', 'protected', 'return', 'sealed', 'super', 'this',
    'throw', 'trait', 'true', 'try', 'type', 'val', 'var', 'while', 'with', 'yield'];
  private static readonly kGroovy: string[] = ['as', 'assert', 'break', 'case', 'catch', 'class', 'const',
    'continue', 'def', 'default', 'do', 'else', 'enum', 'extends', 'false', 'finally', 'for', 'goto', 'if',
    'implements', 'import', 'in', 'instanceof', 'interface', 'new', 'null', 'package', 'return', 'super',
    'switch', 'this', 'throw', 'throws', 'trait', 'true', 'try', 'while'];
  private static readonly kPhp: string[] = ['echo', 'if', 'else', 'elseif', 'endif', 'for', 'foreach', 'while',
    'do', 'switch', 'case', 'default', 'break', 'continue', 'return', 'function', 'class', 'interface', 'trait',
    'extends', 'implements', 'public', 'private', 'protected', 'static', 'final', 'abstract', 'const', 'var',
    'new', 'this', 'self', 'parent', 'namespace', 'use', 'require', 'require_once', 'include', 'include_once',
    'global', 'isset', 'unset', 'empty', 'true', 'false', 'null', 'array', 'list', 'as', 'try', 'catch',
    'finally', 'throw', 'instanceof', 'insteadof', 'clone', 'and', 'or', 'xor', 'yield', 'match', 'fn'];
  private static readonly kPerl: string[] = ['my', 'our', 'local', 'use', 'require', 'sub', 'return', 'if',
    'elsif', 'else', 'unless', 'for', 'foreach', 'while', 'until', 'do', 'last', 'next', 'redo', 'goto',
    'continue', 'package', 'print', 'say', 'warn', 'die', 'eval', 'push', 'pop', 'shift', 'unshift', 'splice',
    'grep', 'map', 'sort', 'split', 'join', 'defined', 'undef', 'scalar', 'ref', 'bless', 'tie', 'untie',
    'state', 'given', 'when', 'default'];

  private constructor() {}
}
