/* ReadingBook's trusted offline renderer. Input is Markdown data, never executable HTML. */
(function (global) {
  'use strict';
  const md = global.markdownit({ html: false, linkify: true, typographer: false, breaks: false });
  const escape = md.utils.escapeHtml;
  const scanDelims = md.inline.State.prototype.scanDelims;
  const cjkBefore = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]$/u;
  const cjkAfter = /^[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Hangul}]/u;
  // Adapt double-star boundaries in answers. Delimiter balancing and token
  // offsets still use the original text, including escapes, code, and math.
  md.inline.State.prototype.scanDelims = function (start, canSplitWord) {
    const result = scanDelims.call(this, start, canSplitWord);
    if (!this.env.answerEmphasis || this.src[start] !== '*' || result.length !== 2) return result;
    const end = start + result.length;
    const before = this.src.slice(Math.max(0, start - 2), start);
    const after = this.src.slice(end, Math.min(end + 2, this.posMax));
    if (cjkBefore.test(before) && /^[\p{Ps}\p{Pi}]/u.test(after)) result.can_open = true;
    if (/[\p{Pe}\p{Pf}。！？、，；：…]$/u.test(before) && cjkAfter.test(after)) result.can_close = true;
    return result;
  };
  // Hide only ReadingBook's standalone provenance markers. HTML stays disabled;
  // code blocks/inline code and every other user comment remain literal. Token
  // line/source offsets still refer to the original, unmodified Markdown.
  const uuid = '[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}';
  const provenanceMarker = new RegExp('^<!-- (?:conversation-message: [A-Za-z0-9][A-Za-z0-9_.:-]{0,127}' +
    '|readingbook-comparison: ' + uuid + '|readingbook-reader-answer: ' + uuid + '/' + uuid + ') -->\\s*$');
  md.block.ruler.before('paragraph', 'readingbook_provenance', function (state, startLine, endLine, silent) {
    if (state.blkIndent !== 0 || state.parentType === 'blockquote' || state.sCount[startLine] >= 4) return false;
    const line = state.src.slice(state.bMarks[startLine] + state.tShift[startLine], state.eMarks[startLine]);
    if (!provenanceMarker.test(line)) return false;
    if (!silent) {
      if (line.startsWith('<!-- readingbook-reader-answer: ')) {
        const token = state.push('readingbook_reader_answer_end', '', 0);
        token.content = line.slice('<!-- readingbook-reader-answer: '.length, line.indexOf(' -->'));
      } else if (line.startsWith('<!-- conversation-message: ')) {
        const token = state.push('readingbook_saved_answer_end', '', 0);
        token.content = 'saved/' + line.slice('<!-- conversation-message: '.length, line.indexOf(' -->'));
      }
      state.line = startLine + 1;
    }
    return true;
  }, { alt: ['paragraph'] });
  md.renderer.rules.readingbook_reader_answer_end = md.renderer.rules.readingbook_saved_answer_end = () => '';

  function identifyReaderAnswers(tokens, env) {
    let start = -1, saved = -1;
    for (let i = 0; i < tokens.length; i++) {
      const token = tokens[i];
      if (token.level !== 0) continue;
      if (token.type === 'heading_open' && token.tag === 'h2' &&
          /^\d+\. (?:完整回答|Markdown 原文片段|渲染区语义摘录)$/.test(tokens[i + 1]?.content) &&
          tokens[i + 4]?.content === '对应问题') saved = i;
      if (token.type === 'readingbook_saved_answer_end' && saved >= 0) {
        tokens[saved].attrSet('data-reader-answer', token.content);
        for (let j = saved; j < i; j++) {
          if (tokens[j].level === 0 && (tokens[j].nesting === 1 || tokens[j].type === 'fence' || tokens[j].type === 'code_block')) tokens[j].attrSet('data-reader-answer-block', token.content);
        }
        saved = -1;
      }
      if (token.type === 'heading_open' && ['h1', 'h2'].includes(token.tag)) {
        start = token.tag === 'h2' && tokens[i + 1]?.content === '书内追问' ? i : -1;
      } else if (token.type === 'readingbook_reader_answer_end' && start >= 0) {
        tokens[start].attrSet('data-reader-answer', token.content);
        let field = '';
        for (let j = start; j < i; j++) {
          const block = tokens[j];
          if (block.level === 0 && block.nesting === 1) block.attrSet('data-reader-answer-block', token.content);
          if (block.type === 'heading_open') { field = tokens[j + 1]?.content; continue; }
          if (block.type !== 'inline') continue;
          if (field === 'AI 解读' && block.content.includes('**')) {
            const children = [];
            md.inline.parse(block.content, md, Object.assign({}, env, { answerEmphasis: true }), children);
            block.children = children;
          } else if (field === '原文引句' || field === '裁图转录') {
            // In the host's citation label parentheses are escaped punctuation;
            // the quoted source itself can still contain genuine inline math.
            let sourceLink = false;
            for (const child of block.children || []) {
              if (child.type === 'link_open') sourceLink = /^readingbook:\/\/book\/[^/]+\/(unit|scan-review)\//i.test(child.attrGet('href') || '');
              else if (child.type === 'link_close') sourceLink = false;
              else if (sourceLink && child.type === 'readingbook_math' && child.meta?.original?.startsWith('\\(')) {
                child.type = 'text'; child.content = md.utils.unescapeAll(child.meta.original); child.meta = null;
              }
            }
          }
        }
        start = -1;
      }
    }
  }
  const environments = '(?:equation|align|alignat|gather|multline|aligned|alignedat|gathered|split|cases|matrix|pmatrix|bmatrix|Bmatrix|vmatrix|Vmatrix|smallmatrix|CD)\\*?';
  const beginEnvironment = new RegExp('^\\\\begin\\{(' + environments + ')\\}');
  let currentRevision = 0;
  let selectionEnabled = false;
  let currentSource = '';
  let sourceDecorations = [];
  let appliedDecorations = new Map();
  let unmappedPassiveDecorations = new Map();
  let sourceFocusRequest = null;
  let decorationsDeferred = false;
  let sourcePress = null;
  let decorationBatchEpoch = 0;
  let sourceDOMIndexes = null;
  const mathClosingFailures = new WeakMap();

  function escapedAt(source, position) {
    let backslashes = 0;
    while (position > 0 && source[--position] === '\\') backslashes++;
    return backslashes % 2 === 1;
  }
  function opening(source, position) {
    const rest = source.slice(position);
    if (rest.startsWith('$$')) return { left: '$$', right: '$$', display: true };
    if (rest.startsWith('\\[')) return { left: '\\[', right: '\\]', display: true };
    if (rest.startsWith('\\(')) return { left: '\\(', right: '\\)', display: false };
    const environment = rest.match(beginEnvironment);
    if (environment) return { left: environment[0], right: '\\end{' + environment[1] + '}', display: true, keep: true };
    if (rest[0] === '$' && rest[1] && !/\s/.test(rest[1])) return { left: '$', right: '$', display: false };
    return null;
  }
  function closing(source, start, delimiter, limit, state) {
    // Repeated unclosed math openers must not each search the same suffix.
    // $$ can overlap itself; keep its original search without a suffix memo.
    const memoizable = delimiter.right !== '$$';
    let failures, failure;
    if (memoizable) {
      failures = mathClosingFailures.get(state);
      if (!failures) { failures = new Map(); mathClosingFailures.set(state, failures); }
      failure = failures.get(delimiter.right);
      if (failure && start >= failure.start && limit <= failure.limit) return -1;
    }
    let position = start;
    while ((position = source.indexOf(delimiter.right, position)) !== -1 && position < limit) {
      if (!escapedAt(source, position) && !(delimiter.right === '$' && (/\s/.test(source[position - 1] || '') || /\d/.test(source[position + 1] || '')))) return position;
      position += delimiter.right.length;
    }
    if (memoizable) failures.set(delimiter.right, { start, limit });
    return -1;
  }
  function mathHTML(source, display, original) {
    try {
      if (source.length > 24_000) throw new Error('公式超过 24,000 字符，已保留原式');
      if (/\\(?:includegraphics|href|url|htmlClass|htmlStyle|htmlId|htmlData)\b/.test(source)) throw new Error('此公式含外部资源或 HTML 命令；安全阅读模式保留原式');
      const output = global.katex.renderToString(source, {
        displayMode: display, throwOnError: true, output: 'htmlAndMathml', trust: false,
        strict: 'ignore', maxExpand: 1_000, maxSize: 20, macros: Object.create(null)
      });
      return '<' + (display ? 'div class="math-display" tabindex="0" role="region" aria-label="公式，可横向滚动"' : 'span class="math-inline"') + '>' + output + '</' + (display ? 'div' : 'span') + '>';
    } catch (error) {
      const message = String(error.message || error).replace(/^KaTeX parse error:\s*/, '').slice(0, 260);
      return '<' + (display ? 'div' : 'span') + ' class="math-error"><strong>公式未能排版：' + escape(message) + '</strong><code>' + escape(original) + '</code></' + (display ? 'div' : 'span') + '>';
    }
  }
  md.inline.ruler.before('escape', 'readingbook_math', function (state, silent) {
    const start = state.pos;
    const delimiter = opening(state.src, start);
    if (!delimiter) return false;
    const end = closing(state.src, start + delimiter.left.length, delimiter, state.posMax, state);
    if (end < 0) return false;
    if (!silent) {
      const token = state.push('readingbook_math', '', 0);
      token.content = delimiter.keep ? state.src.slice(start, end + delimiter.right.length) : state.src.slice(start + delimiter.left.length, end);
      token.meta = { display: delimiter.display, original: state.src.slice(start, end + delimiter.right.length) };
    }
    state.pos = end + delimiter.right.length;
    return true;
  });
  md.renderer.rules.readingbook_math = (tokens, index) => {
    const token = tokens[index], html = mathHTML(token.content, token.meta.display, token.meta.original);
    return sourceBlockHTML(html, token.meta?.readingbookBlock);
  };
  md.block.ruler.before('fence', 'readingbook_math_block', function (state, startLine, endLine, silent) {
    const start = state.bMarks[startLine] + state.tShift[startLine];
    if (state.sCount[startLine] - state.blkIndent >= 4) return false;
    const delimiter = opening(state.src, start);
    if (!delimiter || !delimiter.display) return false;
    const end = closing(state.src, start + delimiter.left.length, delimiter, state.eMarks[endLine - 1], state);
    if (end < 0) return false;
    let finalLine = startLine;
    while (finalLine + 1 < endLine && state.bMarks[finalLine + 1] <= end) {
      finalLine++;
      // A list/quote parser may pass the rest of the document as endLine.
      // Like a fenced code block, math cannot consume a nonempty line that
      // has already left its containing item/quote (including lazy lines).
      if (state.sCount[finalLine] < state.blkIndent && state.bMarks[finalLine] < state.eMarks[finalLine]) return false;
    }
    if (state.src.slice(end + delimiter.right.length, state.eMarks[finalLine]).trim()) return false;
    if (silent) return true;
    const token = state.push('readingbook_math', '', 0);
    token.block = true;
    token.map = [startLine, finalLine + 1];
    token.content = delimiter.keep ? state.src.slice(start, end + delimiter.right.length) : state.src.slice(start + delimiter.left.length, end);
    token.meta = { display: true, original: state.src.slice(start, end + delimiter.right.length) };
    state.line = finalLine + 1;
    return true;
  }, { alt: ['paragraph', 'reference', 'blockquote', 'list'] });

  md.validateLink = function (href) {
    const value = String(href).trim();
    return value.startsWith('#') || /^(https?:|mailto:|readingbook:)/i.test(value) || (!/^[a-z][a-z0-9+.-]*:/i.test(value) && !value.startsWith('//'));
  };
  const defaultLink = md.renderer.rules.link_open || ((tokens, index, options, env, renderer) => renderer.renderToken(tokens, index, options));
  md.renderer.rules.link_open = function (tokens, index, options, env, renderer) {
    const token = tokens[index];
    const href = token.attrGet('href') || '';
    if (!/^(https?:|mailto:|readingbook:|#)/i.test(href)) {
      // A relative document link is visible text, not permission to open a file URL.
      token.attrSet('href', '#'); token.attrSet('data-unavailable-link', 'true');
      token.attrSet('title', '请使用书籍内部引用；不直接打开本机相对路径');
    }
    token.attrSet('rel', 'noreferrer noopener');
    const title = token.attrGet('title') || '';
    if (/^readingbook:\/\/book\/[^/]+\/(document|message)\/[^/?#]+$/i.test(href) && title.startsWith('readingbook-citation:')) {
      const label = title.slice('readingbook-citation:'.length);
      token.attrSet('class', ((token.attrGet('class') || '') + ' reference-citation').trim());
      token.attrSet('title', label + '（点击打开）');
      token.attrSet('aria-label', '查看' + label + '，点击打开');
    }
    return defaultLink(tokens, index, options, env, renderer);
  };
  function relativeImage(source) {
    try {
      const path = decodeURIComponent(String(source).split(/[?#]/)[0]);
      if (!path || /^[a-z][a-z0-9+.-]*:/i.test(path) || path.startsWith('/') || /[\\\x00-\x1f\x7f]/.test(path)) return null;
      const parts = path.split('/');
      if (parts.some(part => !part || part === '.' || part === '..')) return null;
      if (!/\.(png|jpe?g|gif|webp|heic|avif)$/i.test(path)) return null;
      return parts.map(encodeURIComponent).join('/');
    } catch (_) { return null; }
  }
  md.renderer.rules.image = function (tokens, index, options, env) {
    const token = tokens[index], source = token.attrGet('src') || '';
    const description = md.renderer.renderInlineAsText(token.children || [], options, env) || '图片';
    const path = relativeImage(source);
    if (!env.allowImages || !path) return '<span class="image-placeholder" role="note">图片：' + escape(description) + ' · ' + (!path ? '外部或未知图片路径，未加载' : '尚未授权本地图片目录') + '</span>';
    return '<img src="readingbook-renderer://image/' + path + '?v=' + env.revision + '" alt="' + escape(description) + '" loading="eager" decoding="async">';
  };
  md.renderer.rules.table_open = (tokens, index) => '<div class="table-scroll" tabindex="0" role="region" aria-label="表格，可横向滚动"' + sourceBlockAttributes(tokens[index].meta?.readingbookBlock) + '><table>\n';
  md.renderer.rules.table_close = () => '</table></div>\n';
  const defaultHeading = md.renderer.rules.heading_open || ((tokens, index, options, env, renderer) => renderer.renderToken(tokens, index, options));
  md.renderer.rules.heading_open = function (tokens, index, options, env, renderer) {
    const title = tokens[index + 1]?.content || 'heading';
    const stem = title.toLowerCase().replace(/[^\p{L}\p{N} _-]/gu, '').trim().replace(/\s+/g, '-') || 'heading';
    const count = env.headings[stem] || 0; env.headings[stem] = count + 1;
    tokens[index].attrSet('id', stem + (count ? '-' + count : ''));
    return defaultHeading(tokens, index, options, env, renderer);
  };

  // Keep a source map only when every consumed character is accounted for.
  // Transformed escapes/entities, links, code and math never become invented
  // word locations. Their block still has an honest paragraph-level fallback.
  const defaultText = md.renderer.rules.text || ((tokens, index) => escape(tokens[index].content));
  md.renderer.rules.text = function (tokens, index, options, env, renderer) {
    const token = tokens[index], range = token.meta?.readingbookSource;
    const html = defaultText(tokens, index, options, env, renderer);
    if (!range || !token.content) return html;
    return '<span data-source-start="' + range[0] + '" data-source-end="' + range[1] + '">' + html + '</span>';
  };
  function sourceBlockAttributes(range) {
    return range ? ' data-source-block-start="' + range[0] + '" data-source-block-end="' + range[1] + '"' : '';
  }
  function sourceBlockHTML(html, range) {
    return range ? '<div class="source-block"' + sourceBlockAttributes(range) + '>' + html + '</div>' : html;
  }
  for (const type of ['fence', 'code_block']) {
    const original = md.renderer.rules[type];
    md.renderer.rules[type] = (tokens, index, options, env, renderer) => sourceBlockHTML(original(tokens, index, options, env, renderer), tokens[index].meta?.readingbookBlock);
  }
  function prepareSourceMap(tokens, source, enabled) {
    if (!enabled || /\0|\r(?!\n)/.test(source)) return;
    const offsets = [0];
    for (let i = 0; i < source.length; i++) if (source[i] === '\n') offsets.push(i + 1);
    offsets.push(source.length);
    for (let index = 0; index < tokens.length; index++) {
      const token = tokens[index];
      if (token.block && token.map && ['fence', 'code_block', 'readingbook_math', 'table_open'].includes(token.type)) {
        token.meta = Object.assign({}, token.meta, { readingbookBlock: [offsets[token.map[0]] ?? 0, offsets[token.map[1]] ?? source.length] });
      }
      if (token.map && token.nesting === 1 && ['paragraph_open', 'heading_open', 'blockquote_open', 'list_item_open'].includes(token.type)) {
        token.attrSet('data-source-block-start', String(offsets[token.map[0]] ?? 0));
        token.attrSet('data-source-block-end', String(offsets[token.map[1]] ?? source.length));
      }
      if (token.type !== 'inline' || !token.map || !token.children) continue;
      const start = offsets[token.map[0]] ?? 0, end = offsets[token.map[1]] ?? source.length;
      const block = source.slice(start, end), relative = block.indexOf(token.content);
      if (relative < 0 || block.indexOf(token.content, relative + 1) >= 0) continue;
      let cursor = 0, valid = true;
      const mapped = [];
      for (const child of token.children) {
        let raw;
        if (child.type === 'text') {
          raw = child.content;
          mapped.push([child, start + relative + cursor, start + relative + cursor + raw.length]);
        } else if (/^(em|strong|s)_(open|close)$/.test(child.type)) raw = child.markup;
        else if (child.type === 'softbreak') raw = '\n';
        else if (child.type === 'code_inline') raw = child.markup + child.content + child.markup;
        else if (child.type === 'readingbook_math') raw = child.meta.original;
        else { valid = false; break; }
        if (token.content.slice(cursor, cursor + raw.length) !== raw) { valid = false; break; }
        cursor += raw.length;
      }
      if (valid && cursor === token.content.length) for (const [child, from, to] of mapped) {
        child.meta = Object.assign({}, child.meta, { readingbookSource: [from, to] });
      }
    }
  }

  function renderHTML(markdown, options) {
    const settings = options || {};
    const source = String(markdown || '');
    if (source.length > 2_000_000) return '<p class="renderer-note">此段内容过长，请按章节查看；原文未被截断保存。</p>';
    if (settings.plainText) {
      const attributes = settings.sourceText === source && !source.includes('\0') ? ' data-source-start="0" data-source-end="' + source.length + '" data-source-block-start="0" data-source-block-end="' + source.length + '"' : '';
      return '<div class="source-plain"' + attributes + '>' + escape(source).replace(/\r/g, '&#13;') + '</div>';
    }
    const env = { allowImages: !!settings.allowImages, revision: Number(settings.revision) || 0, headings: Object.create(null),
      answerEmphasis: settings.readingContext === 'conversation' || settings.readingContext === 'companion' };
    const tokens = md.parse(source, env);
    if (settings.readingContext === 'notes' && (source.includes('<!-- readingbook-reader-answer: ') || source.includes('<!-- conversation-message: '))) identifyReaderAnswers(tokens, env);
    prepareSourceMap(tokens, source, typeof settings.sourceText === 'string' && settings.sourceText === source);
    let html = md.renderer.render(tokens, md.options, env);
    if (/\\documentclass(?:\[|\{)|\\begin\{document\}/.test(source)) html = '<p class="renderer-note">此处支持 Markdown 内的数学公式与 AMS 环境；完整 LaTeX 文档的宏包和页面排版不在本阅读器范围内。未识别内容保留原文。</p>' + html;
    return html;
  }

  function validatedRange(item, quoteRanges) {
    if (!item || typeof item.id !== 'string' || typeof item.targetID !== 'string' || typeof item.quote !== 'string' || !item.quote || item.quote.length > 32_768) return null;
    const start = item.rangeLocation, length = item.rangeLength;
    if (Number.isSafeInteger(start) && Number.isSafeInteger(length) && start >= 0 && length > 0 && currentSource.slice(start, start + length) === item.quote) return [start, start + length];
    if (quoteRanges.has(item.quote)) return quoteRanges.get(item.quote);
    const found = currentSource.indexOf(item.quote);
    const result = found < 0 || currentSource.indexOf(item.quote, found + 1) >= 0 ? null : [found, found + item.quote.length];
    quoteRanges.set(item.quote, result);
    return result;
  }
  // Build once from the original trusted DOM. Marks inserted below do not add
  // source ranges. Preserve DOM order for literal hosts and shortest-block /
  // DOM-order ties for the honest paragraph fallback.
  function sourceIntervalIndex(nodes, startKey, endKey, shortest) {
    const entries = Array.from(nodes, (node, order) => ({ node, order, start: Number(node.dataset[startKey]), end: Number(node.dataset[endKey]) }))
      .filter(entry => Number.isFinite(entry.start) && Number.isFinite(entry.end))
      .sort((a, b) => a.start - b.start || a.order - b.order);
    const compare = shortest ? (a, b) => (a.end - a.start) - (b.end - b.start) || a.order - b.order : (a, b) => a.order - b.order;
    function build(first, last) {
      if (first >= last) return null;
      const middle = (first + last) >> 1, entry = entries[middle];
      const left = build(first, middle), right = build(middle + 1, last);
      let best = entry;
      if (left && compare(left.best, best) < 0) best = left.best;
      if (right && compare(right.best, best) < 0) best = right.best;
      return { entry, left, right, best, minStart: entries[first].start, maxEnd: Math.max(entry.end, left?.maxEnd ?? -Infinity, right?.maxEnd ?? -Infinity) };
    }
    const tree = build(0, entries.length);
    return (from, to) => {
      let best = null;
      function visit(branch) {
        if (!branch || branch.minStart > from || branch.maxEnd < to || (best && compare(branch.best, best) >= 0)) return;
        const entry = branch.entry;
        if (entry.start <= from && entry.end >= to && (!best || compare(entry, best) < 0)) best = entry;
        const a = branch.left, b = branch.right;
        if (a && b && compare(b.best, a.best) < 0) { visit(b); visit(a); }
        else { visit(a); visit(b); }
      }
      visit(tree);
      return best?.node ?? null;
    };
  }
  function addSourceDecorations(root, additions) {
    const incoming = additions || sourceDecorations;
    if (!incoming.length) return;
    // Decoration spans only wrap text inside the original source hosts. They
    // never add, replace or remove those hosts/blocks, so every progressive
    // batch can share the same immutable indexes for this rendered document.
    if (sourceDOMIndexes?.root !== root) {
      sourceDOMIndexes = {
        root,
        findHost: sourceIntervalIndex(root.querySelectorAll('[data-source-start]'), 'sourceStart', 'sourceEnd', false),
        findBlock: sourceIntervalIndex(root.querySelectorAll('[data-source-block-start]'), 'sourceBlockStart', 'sourceBlockEnd', true),
        hostStates: new WeakMap()
      };
    }
    const { findHost, findBlock } = sourceDOMIndexes;
    const quoteRanges = new Map();
    let approximateCount = 0;
    for (const item of incoming) {
      const range = validatedRange(item, quoteRanges);
      if (!range) continue;
      const host = findHost(range[0], range[1]);
      // One literal source span is sufficient. Never cross a math/link/code node.
      if (host) {
        let state = sourceDOMIndexes.hostStates.get(host);
        if (!state) {
          state = { min: Infinity, max: -Infinity, cursor: null };
          for (const marker of host.querySelectorAll('.source-mention')) {
            state.min = Math.min(state.min, Number(marker.dataset.decorationStart));
            state.max = Math.max(state.max, Number(marker.dataset.decorationEnd));
          }
          sourceDOMIndexes.hostStates.set(host, state);
        }
        const from = range[0] - Number(host.dataset.sourceStart), to = range[1] - Number(host.dataset.sourceStart);
        const walker = document.createTreeWalker(host, NodeFilter.SHOW_TEXT);
        let textNode, passed = 0, begin = null, finish = null;
        // Monotone, disjoint marks are the common dense-page case. Resume at
        // the last inserted wrapper instead of revisiting the whole prefix.
        // Start at its original offset: nextNode visits its text once, then
        // advances to the remaining source. Arbitrary/nested order uses the
        // unchanged full walker. No selection or source node is pre-split.
        const cursor = state.cursor;
        if (cursor && range[0] >= cursor.to && cursor.node.isConnected && host.contains(cursor.node)) {
          walker.currentNode = cursor.node;
          passed = cursor.from - Number(host.dataset.sourceStart);
        }
        while ((textNode = walker.nextNode())) {
          const next = passed + textNode.length;
          if (!begin && from >= passed && from < next) begin = [textNode, from - passed];
          if (to > passed && to <= next) { finish = [textNode, to - passed]; break; }
          passed = next;
        }
        if (begin && finish) {
          const domRange = document.createRange(); domRange.setStart(...begin); domRange.setEnd(...finish);
          // Containment can be represented without changing source bytes or
          // cloning an existing mark: a sentence may contain clickable terms.
          // Crossing intervals have no honest nested DOM representation.
          const disjointExtent = range[0] >= state.max || range[1] <= state.min;
          const crosses = !disjointExtent && Array.from(host.querySelectorAll('.source-mention')).some(marker => {
            const start = Number(marker.dataset.decorationStart), end = Number(marker.dataset.decorationEnd);
            return (range[0] < start && start < range[1] && range[1] < end) ||
              (start < range[0] && range[0] < end && end < range[1]);
          });
          // If a new outer range ends at a nested mark's text boundary,
          // extractContents would otherwise clone that partly selected wrapper.
          // Promote exact boundaries to include the existing node itself.
          let startMark = begin[0].parentElement.closest('.source-mention');
          while (startMark && host.contains(startMark)) {
            if (Number(startMark.dataset.decorationStart) === range[0] && Number(startMark.dataset.decorationEnd) <= range[1]) domRange.setStartBefore(startMark);
            startMark = startMark.parentElement.closest('.source-mention');
          }
          let endMark = finish[0].parentElement.closest('.source-mention');
          while (endMark && host.contains(endMark)) {
            if (Number(endMark.dataset.decorationEnd) === range[1] && Number(endMark.dataset.decorationStart) >= range[0]) domRange.setEndAfter(endMark);
            endMark = endMark.parentElement.closest('.source-mention');
          }
          if (domRange.toString() === item.quote && !crosses) {
            const marker = document.createElement('span'); marker.className = 'source-mention';
            describeDecoration(marker, item, range);
            marker.tabIndex = 0; marker.setAttribute('role', 'button'); marker.setAttribute('aria-label', '查看“' + item.quote + '”的关联内容');
            marker.title = '查看关联内容';
            marker.appendChild(domRange.extractContents()); domRange.insertNode(marker);
            state.min = Math.min(state.min, range[0]); state.max = Math.max(state.max, range[1]);
            state.cursor = { node: marker, from: range[0], to: range[1] };
            unmappedPassiveDecorations.delete(item.id);
            if (sourceFocusRequest?.id === item.id) focusSourceNode(marker, sourceFocusRequest);
            continue;
          }
        }
      }
      // A derived sentence is an optional hover affordance. Complex Markdown
      // must not gain a paragraph button for every unmappable sentence.
      if (item.passive) { unmappedPassiveDecorations.set(item.id, { identity: decorationIdentity(item), range }); continue; }
      const block = findBlock(range[0], range[1]);
      if (block) {
        const marker = document.createElement('button'); marker.className = 'source-paragraph-link';
        describeDecoration(marker, item, range);
        marker.textContent = item.quote.length > 22 ? item.quote.slice(0, 22) + '…' : item.quote;
        marker.title = '定位到本段；此处的 Markdown 结构不支持可靠词位映射';
        marker.setAttribute('aria-label', marker.textContent + '，段落关联，非精确词位'); block.appendChild(marker); approximateCount++;
        if (sourceFocusRequest?.id === item.id) focusSourceNode(marker, sourceFocusRequest);
      }
    }
    if (approximateCount && !root.querySelector('.source-location-note')) {
      const note = document.createElement('p'); note.className = 'source-location-note';
      note.textContent = '部分关联显示在对应段落末尾；公式、链接或复杂排版保留原样，未推测词语位置。'; root.appendChild(note);
    }
  }
  function describeDecoration(marker, item, range) {
    marker.dataset.sourceDecoration = item.id; marker.dataset.sourceTarget = item.targetID;
    marker.dataset.sourceRole = item.interaction === 'term' ? 'term' : 'passage';
    marker.dataset.sourcePassive = item.passive ? 'true' : 'false';
    marker.dataset.decorationStart = String(range[0]); marker.dataset.decorationEnd = String(range[1]);
  }
  function decorationIdentity(item) {
    return JSON.stringify([item.id, item.targetID, item.quote, item.rangeLocation, item.rangeLength, item.interaction === 'term' ? 'term' : 'passage', !!item.passive]);
  }
  function appendDecorationBatches(root, additions, next) {
    const epoch = ++decorationBatchEpoch, revision = currentRevision;
    const pending = new Set(additions.map(item => item.id));
    appliedDecorations = new Map(Array.from(next).filter(([id]) => !pending.has(id)));
    let cursor = 0;
    function step() {
      if (epoch !== decorationBatchEpoch || revision !== currentRevision || !root.isConnected) return;
      if (sourcePress || global.getSelection?.()?.isCollapsed === false) { decorationsDeferred = true; return; }
      // Small changes remain synchronous. Large result bursts allow a frame
      // between batches instead of blocking selection/scroll for the full list.
      const end = Math.min(additions.length, cursor + (additions.length <= 64 ? 64 : 24));
      const batch = additions.slice(cursor, end);
      addSourceDecorations(root, batch);
      for (const item of batch) appliedDecorations.set(item.id, next.get(item.id));
      cursor = end; reportHeight();
      if (cursor < additions.length) global.requestAnimationFrame(step);
    }
    step();
  }
  function applyDecorations() {
    const root = global.document?.getElementById('content');
    if (!root) return false;
    // Do not detach a reader's live text selection or an in-progress click.
    if (sourcePress || global.getSelection?.()?.isCollapsed === false) { decorationsDeferred = true; return false; }
    decorationsDeferred = false;
    // Removal/changed nesting may detach the old cursor or alter its extent.
    // Rebuild these small traversal hints lazily once per update, while all
    // progressive batches still share the immutable base source indexes.
    if (sourceDOMIndexes?.root === root) sourceDOMIndexes.hostStates = new WeakMap();
    const next = new Map(sourceDecorations.filter(item => item && typeof item.id === 'string').map(item => [item.id, decorationIdentity(item)]));
    const changedRanges = [];
    root.querySelectorAll('[data-source-decoration]').forEach(node => {
      const id = node.dataset.sourceDecoration;
      if (next.get(id) === appliedDecorations.get(id)) return;
      changedRanges.push([Number(node.dataset.decorationStart), Number(node.dataset.decorationEnd)]);
      if (node.classList.contains('source-mention')) node.replaceWith(...Array.from(node.childNodes));
      else node.remove();
    });
    const additions = sourceDecorations.filter(item => item && typeof item.id === 'string' && next.get(item.id) !== appliedDecorations.get(item.id));
    const quoteRanges = new Map();
    for (const item of additions) { const range = validatedRange(item, quoteRanges); if (range) changedRanges.push(range); }
    // A crossing neighbor may have forced an otherwise literal term into the
    // paragraph fallback. Retry only affected fallbacks after neighbors change.
    const retryIDs = new Set();
    // Failed passive ranges have no fallback DOM node. Keep only those small
    // unresolved records and retry when an overlapping neighbor changes, never
    // on each animation frame or each progressive batch.
    const merged = [];
    for (const range of changedRanges.sort((a, b) => a[0] - b[0])) {
      const last = merged[merged.length - 1];
      if (last && range[0] <= last[1]) last[1] = Math.max(last[1], range[1]);
      else merged.push(range.slice());
    }
    const intersectsChanges = (from, to) => {
      let left = 0, right = merged.length;
      while (left < right) { const middle = (left + right) >> 1; if (merged[middle][1] <= from) left = middle + 1; else right = middle; }
      return left < merged.length && merged[left][0] < to;
    };
    for (const [id, failed] of unmappedPassiveDecorations) {
      if (next.get(id) !== failed.identity) unmappedPassiveDecorations.delete(id);
      else if (intersectsChanges(...failed.range)) retryIDs.add(id);
    }
    root.querySelectorAll('.source-paragraph-link').forEach(node => {
      const from = Number(node.dataset.decorationStart), to = Number(node.dataset.decorationEnd);
      if (intersectsChanges(from, to)) { retryIDs.add(node.dataset.sourceDecoration); node.remove(); }
    });
    const additionIDs = new Set(additions.map(item => item.id));
    for (const item of sourceDecorations) if (item && retryIDs.has(item.id) && !additionIDs.has(item.id)) { additions.push(item); additionIDs.add(item.id); }
    if (sourceFocusRequest && !next.has(sourceFocusRequest.id)) sourceFocusRequest = null;
    appendDecorationBatches(root, additions, next);
    if (!root.querySelector('.source-paragraph-link')) root.querySelectorAll('.source-location-note').forEach(node => node.remove());
    reportHeight();
    return true;
  }
  function updateDecorations(items, options) {
    if (Number(options?.revision) !== currentRevision) return false;
    sourceDecorations = Array.isArray(items) ? items.slice(0, 5_000) : [];
    return applyDecorations();
  }
  function updatePresentation(options) {
    if (Number(options?.revision) !== currentRevision) return false;
    selectionEnabled = !!options.selectionEnabled;
    document.documentElement.dataset.theme = options.theme === 'dark' ? 'dark' : 'light';
    document.documentElement.dataset.readingStyle = options.readingStyle === 'companion' ? 'companion' : 'body';
    const role = ['source', 'companion', 'conversation', 'notes', 'knowledge'].includes(options.readingContext) ? options.readingContext : 'knowledge';
    document.documentElement.dataset.readingContext = role;
    const scale = Number.isFinite(Number(options.textScale)) ? Math.min(1.6, Math.max(0.8, Number(options.textScale))) : 1;
    const size = Number.isFinite(options.fontSize) ? Math.min(36, Math.max(12, options.fontSize)) : (options.readingStyle === 'companion' ? 18 : 16) * scale;
    const family = typeof options.fontFamily === 'string' && options.fontFamily.length <= 1024 ? options.fontFamily : '';
    // Font settings are presentation only. Do not replace body nodes, clear a
    // live selection or reset citation/KaTeX identity when the reader resizes.
    document.documentElement.style.fontSize = size + 'px';
    document.documentElement.style.fontFamily = family;
    reportHeight();
    document.fonts?.ready.then(reportHeight);
    return true;
  }
  function focusSourceNode(node, request) {
    if (request !== sourceFocusRequest || request.revision !== currentRevision) return;
    node.classList.add('source-focused');
    // First allow the fitted WebView to receive its new content height.
    global.requestAnimationFrame(() => global.requestAnimationFrame(() => {
      if (request !== sourceFocusRequest || request.revision !== currentRevision || !node.isConnected) return;
      const rect = node.getBoundingClientRect(), parent = document.getElementById('content').getBoundingClientRect();
      global.webkit?.messageHandlers?.readingbookSourceFocus?.postMessage({ id: request.id, y: Math.max(0, rect.top - parent.top - 12), height: rect.height + 24, revision: request.revision });
    }));
  }
  function focusDecoration(id) {
    const root = document.getElementById('content');
    root.querySelectorAll('.source-focused').forEach(node => node.classList.remove('source-focused'));
    sourceFocusRequest = null;
    if (id == null) return true;
    if (typeof id !== 'string' || !sourceDecorations.some(item => item?.id === id)) return false;
    const request = { id, revision: currentRevision }; sourceFocusRequest = request;
    const node = Array.from(root.querySelectorAll('[data-source-decoration]')).find(node => node.dataset.sourceDecoration === id);
    if (node) focusSourceNode(node, request);
    // A later progressive batch applies this same revision-bound request.
    return true;
  }
  // The SwiftUI article owns scrolling. Publish coordinates in this fitted
  // document after its fonts settle; scrolling this WKWebView would do nothing.
  async function locateReaderAnswer(key, field, needle, revision) {
    if (revision !== currentRevision) return null;
    const root = document.getElementById('content');
    root.querySelectorAll('[data-located-answer], [data-answer-focus]').forEach(node => {
      node.removeAttribute('data-located-answer'); node.removeAttribute('data-answer-focus');
    });
    global.CSS?.highlights?.delete('reader-answer-match');
    if (!key) return null;
    const starts = [...root.querySelectorAll('[data-reader-answer]')].filter(node => node.dataset.readerAnswer === key);
    if (starts.length !== 1) return null;
    const heading = starts[0];
    heading.dataset.locatedAnswer = key;
    const section = [...root.querySelectorAll('[data-reader-answer-block]')].filter(node => node.dataset.readerAnswerBlock === key);
    const label = key.startsWith('saved/')
      ? (field === 'interpretation' ? '回答内容' : '对应问题')
      : (field === 'interpretation' ? 'AI 解读' : '读者提问');
    const index = section.findIndex(node => node.tagName === 'H3' && node.textContent === label);
    let target = section[index + 1] || heading;
    let matchRange = null;
    if (index >= 0 && needle) {
      const contents = section.slice(index + 1);
      const nextHeading = key.startsWith('saved/') && field === 'interpretation' ? -1 : contents.findIndex(node => node.tagName === 'H3');
      const blocks = nextHeading < 0 ? contents : contents.slice(0, nextHeading);
      const runs = [];
      for (const block of blocks) {
        const walker = document.createTreeWalker(block, NodeFilter.SHOW_TEXT);
        while (walker.nextNode()) {
          const node = walker.currentNode;
          if (node.length && !node.parentElement.closest('.katex-mathml')) runs.push({ node, block });
        }
      }
      // Search folds PDF line breaks and consecutive spaces. Keep the original
      // node offsets so a match across formatting or paragraphs can be marked.
      const pattern = new RegExp(needle.split(/\s+/u).map(md.utils.escapeRE).join('\\s+'), 'u');
      for (const separator of ['\n', '']) {
        let lastBlock = null, length = 0;
        const parts = [];
        for (const run of runs) {
          if (lastBlock && run.block !== lastBlock) { parts.push(separator); length += separator.length; }
          run.offset = length;
          parts.push(run.node.data); length += run.node.length; lastBlock = run.block;
        }
        const found = pattern.exec(parts.join(''));
        if (!found) continue;
        const end = found.index + found[0].length;
        const first = runs.find(run => run.offset + run.node.length > found.index);
        const last = runs.find(run => run.offset + run.node.length >= end);
        if (!first || !last) break;
        target = first.block;
        matchRange = document.createRange();
        matchRange.setStart(first.node, Math.max(0, found.index - first.offset));
        matchRange.setEnd(last.node, Math.max(0, end - last.offset));
        break;
      }
    }
    target.dataset.answerFocus = key;
    if (matchRange && global.CSS?.highlights && global.Highlight) {
      global.CSS.highlights.set('reader-answer-match', new Highlight(matchRange));
    }
    await document.fonts?.ready;
    await new Promise(resolve => global.requestAnimationFrame(resolve));
    if (revision !== currentRevision || !target.isConnected || target.dataset.answerFocus !== key) return null;
    const rect = matchRange?.getClientRects()[0] ?? target.getBoundingClientRect();
    return { y: rect.top + global.scrollY, height: rect.height };
  }
  function contentHeight() {
    const rect = document.getElementById('content').getBoundingClientRect();
    return rect.width > 1 ? Math.ceil(rect.height + 2) : null;
  }
  let heightScheduled = false;
  function reportHeight() {
    if (heightScheduled || !global.document) return;
    heightScheduled = true;
    global.requestAnimationFrame(() => {
      heightScheduled = false;
      const height = contentHeight();
      if (height !== null) global.webkit?.messageHandlers?.readingbookSize?.postMessage({ height, revision: currentRevision });
    });
  }
  function render(markdown, options) {
    const settings = options || {};
    currentRevision = Number(settings.revision) || 0;
    selectionEnabled = !!settings.selectionEnabled;
    currentSource = typeof settings.sourceText === 'string' ? settings.sourceText : String(markdown || '');
    sourceDecorations = Array.isArray(settings.sourceDecorations) ? settings.sourceDecorations.slice(0, 5_000) : [];
    global.getSelection?.()?.removeAllRanges();
    document.documentElement.dataset.theme = settings.theme === 'dark' ? 'dark' : 'light';
    document.documentElement.dataset.readingStyle = settings.readingStyle === 'companion' ? 'companion' : 'body';
    updatePresentation(settings);
    const root = document.getElementById('content');
    // render() may be called again with the same external revision. Its new
    // DOM must never reuse indexes pointing into the detached previous body.
    sourceDOMIndexes = null;
    root.innerHTML = renderHTML(markdown, settings);
    appliedDecorations = new Map(); unmappedPassiveDecorations = new Map(); sourceFocusRequest = null; decorationsDeferred = false; sourcePress = null;
    applyDecorations();
    root.querySelectorAll('img').forEach(image => {
      image.addEventListener('load', reportHeight, { once: true });
      image.addEventListener('error', () => {
        const placeholder = document.createElement('span');
        placeholder.className = 'image-placeholder'; placeholder.setAttribute('role', 'note');
        placeholder.textContent = '图片：' + image.alt + ' · 路径不在授权目录内、文件缺失或格式不受支持';
        image.replaceWith(placeholder); reportHeight();
      }, { once: true });
    });
    reportHeight();
    document.fonts?.ready.then(reportHeight);
    // A newly attached preview may wait for a display frame. Give its host
    // the first size in the render result; observers can refine it later.
    return contentHeight();
  }
  global.ReadingBookMarkdown = Object.freeze({ render, renderHTML, focusDecoration, locateReaderAnswer, updateDecorations, updatePresentation });
  if (global.document) {
    let selectionTimer = null;
    let lastSelectionKey = '';
    function sourceMarker(target, interaction) {
      if (!target?.closest) return null;
      const nearest = target.closest('[data-source-decoration]');
      if (!nearest) return null;
      if (interaction === 'hover') {
        // Moving over a named term in a translated sentence keeps the sentence
        // translation steady; clicking the term opens its own entity card.
        return nearest.closest('.source-mention[data-source-role="passage"]') || nearest;
      }
      return nearest.closest('[data-source-role="term"]') || nearest;
    }
    function reportSourceHover(node, activated, event) {
      if (!node || (!activated && (sourcePress || global.getSelection()?.isCollapsed === false))) {
        global.webkit?.messageHandlers?.readingbookSourceHover?.postMessage({leaving:true,revision:currentRevision}); return;
      }
      const rectangles=Array.from(node.getClientRects());
      const rect=rectangles.find(rect=>event && event.clientX>=rect.left && event.clientX<=rect.right && event.clientY>=rect.top && event.clientY<=rect.bottom) || rectangles[0] || node.getBoundingClientRect();
      global.webkit?.messageHandlers?.readingbookSourceHover?.postMessage({id:node.dataset.sourceDecoration,rect:{x:rect.x,y:rect.y,width:rect.width,height:rect.height},activated:!!activated,revision:currentRevision});
    }
    document.addEventListener('mouseover', event => {
      const node=sourceMarker(event.target,'hover');
      if(node && node !== sourceMarker(event.relatedTarget,'hover')) reportSourceHover(node,false,event);
    });
    document.addEventListener('mouseout', event => {
      const node=sourceMarker(event.target,'hover');
      if(node && node !== sourceMarker(event.relatedTarget,'hover')) reportSourceHover(null,false);
    });
    function finishSourcePress() {
      const press = sourcePress;
      if (press?.node.isConnected) press.node.tabIndex = 0;
      sourcePress = null;
      if (decorationsDeferred) applyDecorations();
    }
    function selectionCitations(root, range) {
      const selector = 'a[href^="readingbook://book/"][href*="/unit/"]';
      const links = Array.from(root.querySelectorAll(selector));
      const selected = links.filter(link => range.intersectsNode(link));
      const nearestBlock = node => (node.nodeType === Node.TEXT_NODE ? node.parentElement : node)?.closest?.('p,li,td,th,blockquote');
      const withoutLocators = fragment => {
        fragment.querySelectorAll(selector + ', a[href*="/quote-review/"], a[href*="/scan-review/"]').forEach(node => node.remove());
        return fragment.textContent.trim();
      };
      const start = nearestBlock(range.startContainer), end = nearestBlock(range.endContainer);
      if (start && start === end && root.contains(start)) {
        const localLinks = links.filter(link => start.contains(link));
        if (localLinks.length === 1) selected.push(localLinks[0]);
        else {
          const after = range.cloneRange();
          after.collapse(false);
          for (const link of localLinks) {
            const gap = after.cloneRange(); gap.setEndBefore(link);
            if (gap.compareBoundaryPoints(Range.START_TO_START, after) === 0 &&
                /^[\s\p{P}]*$/u.test(withoutLocators(gap.cloneContents()))) selected.push(link);
          }
        }
      }
      // A sentence ending a paragraph can introduce the quotation blocks or
      // the source-only footer immediately under it. Unrelated prose and a new
      // heading end that group, even when they have citations of their own.
      if (end?.matches('p,blockquote') && root.contains(end)) {
        const tail = range.cloneRange(); tail.collapse(false); tail.setEnd(end, end.childNodes.length);
        if (/^[\s\p{P}]*$/u.test(withoutLocators(tail.cloneContents()))) {
          const sourcePrefix = /^(?:(?:原文|引文|出处|來源|来源|source|citation)(?:\s*[一二三四\d]+)?\s*[:：.、]?\s*)/iu;
          const quoteOnly = /^(?:“[^”]+”|「[^」]+」|『[^』]+』|"[^"]+")[\s\p{P}]*$/su;
          const quoteLabel = /^[^。！？“”「」『』"\n:：—–]{1,32}(?:[:：]|[—–]+)\s*/u;
          let sibling = end.nextElementSibling;
          for (let i = 0; i < 4 && sibling; i++, sibling = sibling.nextElementSibling) {
            if (!sibling.matches('p,blockquote')) break;
            const citations = Array.from(sibling.querySelectorAll(selector));
            const blockText = withoutLocators(sibling.cloneNode(true)).replace(sourcePrefix, '');
            const footer = citations.length && /^[\s\p{P}]*$/u.test(blockText);
            const labelledQuote = citations.some(link => new URL(link.href).searchParams.has('quote')) &&
              quoteOnly.test(blockText.replace(quoteLabel, ''));
            if (!sibling.matches('blockquote') && !footer && !quoteOnly.test(blockText) && !labelledQuote) break;
            selected.push(...citations);
          }
        }
      }
      return Array.from(new Set(selected.map(link => link.getAttribute('href')))).slice(0, 8);
    }
    function reportSelection() {
      if (!selectionEnabled) return;
      const root = document.getElementById('content'), selection = global.getSelection();
      let text = '', containsMath = false, sourceLocation = null, sourceLength = null, citationLinks = [];
      if (root && selection && selection.rangeCount === 1 && !selection.isCollapsed &&
          root.contains(selection.anchorNode) && root.contains(selection.focusNode)) {
        const range = selection.getRangeAt(0);
        containsMath = Array.from(root.querySelectorAll('.math-inline, .math-display, .math-error')).some(node => range.intersectsNode(node));
        // KaTeX has an accessible MathML copy and a visual HTML copy. Preserve the
        // selected semantic text once; exact TeX belongs to the source selector.
        const fragment = range.cloneContents();
        fragment.querySelectorAll('a[href^="readingbook://book/"][href*="/quote-review/"]').forEach(node => node.remove());
        fragment.querySelectorAll('.source-paragraph-link, .source-location-note').forEach(node => node.remove());
        fragment.querySelectorAll('.katex-mathml').forEach(node => node.remove());
        const container = document.createElement('div'); container.appendChild(fragment);
        container.querySelectorAll('br').forEach(node => node.replaceWith(document.createTextNode('\n')));
        container.querySelectorAll('p,li,pre,tr,h1,h2,h3,h4,h5,h6,blockquote,.math-display').forEach(node => node.appendChild(document.createTextNode('\n')));
        text = container.textContent || '';
        if (text.length > 32_768) text = ''; // Never silently truncate a saved excerpt.
        if (text && text.length <= 4096) citationLinks = selectionCitations(root, range);
        const sourcePoint = (node, offset) => {
          const parent = node.nodeType === Node.TEXT_NODE ? node.parentElement : node;
          const host = parent?.closest?.('[data-source-start]');
          if (!host || !root.contains(host)) return null;
          const before = document.createRange(); before.selectNodeContents(host); before.setEnd(node, offset);
          return Number(host.dataset.sourceStart) + before.toString().length;
        };
        if (!containsMath) {
          const start = sourcePoint(range.startContainer, range.startOffset), end = sourcePoint(range.endContainer, range.endOffset);
          if (start !== null && end !== null && end > start && currentSource.slice(start, end) === text) {
            sourceLocation = start; sourceLength = end - start;
          }
        }
      }
      const key = JSON.stringify([currentRevision, containsMath, text, sourceLocation, sourceLength, citationLinks]);
      if (key === lastSelectionKey) return;
      lastSelectionKey = key;
      global.webkit?.messageHandlers?.readingbookSelection?.postMessage({ text, containsMath, sourceLocation, sourceLength, citationLinks, revision: currentRevision });
    }
    document.addEventListener('selectionchange', () => {
      clearTimeout(selectionTimer);
      selectionTimer = setTimeout(reportSelection, 80);
      if (decorationsDeferred && global.getSelection()?.isCollapsed !== false) applyDecorations();
    });
    new ResizeObserver(reportHeight).observe(document.getElementById('content'));
    global.addEventListener('resize', reportHeight);
    // Focusable inline spans can suppress native drag selection in Chromium /
    // WebKit. Keep keyboard focusability between gestures, while mouse selection
    // uses ordinary text behavior. No pointer capture or manual text offsets.
    document.addEventListener('mousedown', event => {
      finishSourcePress();
      reportSourceHover(null,false);
      const node = event.target.closest?.('.source-mention');
      if (!node || event.button !== 0) return;
      sourcePress = { node, x: event.clientX, y: event.clientY, dragged: false };
      if (document.activeElement === node) node.blur();
      node.removeAttribute('tabindex');
    }, true);
    document.addEventListener('mousemove', event => {
      if (sourcePress && Math.hypot(event.clientX - sourcePress.x, event.clientY - sourcePress.y) > 4) sourcePress.dragged = true;
    }, true);
    document.addEventListener('mouseup', () => {
      const press = sourcePress;
      setTimeout(() => { if (sourcePress === press) finishSourcePress(); }, 0);
    }, true);
    global.addEventListener('blur', finishSourcePress);
    document.addEventListener('click', event => {
      const marker = sourceMarker(event.target,'click');
      if (marker) {
        // A drag selection ending on a mention should remain a selection.
        if (event.detail !== 0 && (sourcePress?.dragged || global.getSelection()?.isCollapsed === false)) return;
        event.preventDefault();
        reportSourceHover(marker,true,event);
        global.webkit?.messageHandlers?.readingbookSourceTap?.postMessage({ id: marker.dataset.sourceDecoration, targetID: marker.dataset.sourceTarget, revision: currentRevision });
        return;
      }
      const link = event.target.closest?.('a');
      if (!link) return;
      event.preventDefault();
      if (link.dataset.unavailableLink) return;
      const href = link.getAttribute('href') || '';
      if (href.startsWith('#')) {
        try { document.getElementById(decodeURIComponent(href.slice(1)))?.scrollIntoView({ block: 'start' }); } catch (_) { }
      } else if (/^(readingbook:|https?:|mailto:)/i.test(href)) {
        global.webkit?.messageHandlers?.readingbookLink?.postMessage({ href, revision: currentRevision });
      }
    });
    document.addEventListener('keydown', event => {
      const marker = event.target.closest?.('[data-source-decoration]');
      if (marker && (event.key === 'Enter' || event.key === ' ')) {
        event.preventDefault(); marker.click();
      }
    });
  }
})(typeof window === 'undefined' ? globalThis : window);
