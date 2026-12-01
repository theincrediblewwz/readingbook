/* Execute the shipped offline parser, without WebKit, a DOM, network or npm. */
'use strict';
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const crypto = require('node:crypto');
const assert = require('node:assert/strict');
const root = path.resolve(__dirname, '..');
const resource = path.join(root, 'Sources/ReadingBook/Resources/Markdown');
const renderer = path.join(resource, 'renderer.js');
const vendor = path.join(resource, 'vendor/markdown-it/browser/markdown-it.umd.min.js');
const context = { markdownit: require(vendor), katex: require(path.join(resource, 'vendor/katex/katex.min.js')) };
vm.runInNewContext(fs.readFileSync(renderer, 'utf8'), context, { filename: renderer, timeout: 3000 });
const render = context.ReadingBookMarkdown.renderHTML;
const marker = '<!-- conversation-message: 00000000-0000-4000-8000-000000000031 -->';
const results = [];
function check(name, source, options, verify) {
  const original = Buffer.from(source, 'utf8');
  let html;
  try {
    html = render(source, options || {});
    verify(html);
    assert.deepEqual(Buffer.from(source, 'utf8'), original);
    results.push({ name, passed: true, source, html });
  } catch (error) { results.push({ name, passed: false, source, html, error: String(error) }); }
}
check('standalone-host-marker-hidden-prose-retained', '前文。\n\n' + marker + '\n\n后文 e\u0301 👩🏽‍💻。', {}, html => {
  assert(!html.includes('conversation-message')); assert(html.includes('前文。')); assert(html.includes('后文 e\u0301 👩🏽‍💻。'));
});
const uuid = '00000000-0000-4000-8000-000000000031';
const comparisonMarker = '<!-- readingbook-comparison: ' + uuid + ' -->';
const readerAnswerMarker = '<!-- readingbook-reader-answer: ' + uuid + '/' + uuid + ' -->';
const savedDocument = ['## 1. 完整回答', '### 对应问题', '读者的问题', '### 回答内容',
  '正文', '## 回答自己的标题', '继续读', marker].join('\n\n');
check('saved-chat-question-and-answer-are-addressable', savedDocument, { readingContext: 'notes' }, html => {
  assert(html.includes('data-reader-answer="saved/' + uuid + '"'));
  assert(html.includes('data-reader-answer-block="saved/' + uuid + '">继续读'));
  assert(!html.includes('conversation-message'));
});
check('a-fenced-saved-chat-is-only-an-example', ['~~~markdown', savedDocument, '~~~'].join('\n'),
  { readingContext: 'notes' }, html => { assert(!html.includes('data-reader-answer=')); assert(html.includes('conversation-message')); });
const answerDocument = ['## 书内追问', '### 原文引句', '> 原句正文里的公式 \\(x+1\\) 。',
  '[书名 \\(1790\\)](readingbook://book/' + uuid + '/unit/u1)', '### 读者提问', '为什么？',
  '### AI 解读', '**不能这么说。**这里容易误解。', readerAnswerMarker].join('\n\n');
check('saved-reader-answer-identifies-section-and-renders-its-own-cjk-emphasis', answerDocument,
  { readingContext: 'notes' }, html => {
    assert(html.includes('data-reader-answer="' + uuid + '/' + uuid + '"'));
    assert(html.includes('<strong>不能这么说。</strong>这里'));
    assert(!html.includes('readingbook-reader-answer:'));
  });
check('saved-reader-source-title-keeps-literal-year-and-quoted-math', answerDocument,
  { readingContext: 'notes' }, html => {
    assert(html.includes('>书名 (1790)</a>'));
    assert.equal((html.match(/class="math-inline"/g) || []).length, 1);
  });
check('ordinary-note-markdown-and-fenced-marker-stay-authored',
  '**不能这么说。**这里仍是作者原稿。\n\n```\n' + answerDocument + '\n```',
  { readingContext: 'notes' }, html => {
    assert(html.includes('**不能这么说。**')); assert(!html.includes('data-reader-answer='));
    assert(html.includes('readingbook-reader-answer:'));
  });
check('knowledge-note-displays-old-and-new-sections-without-host-markers',
  ['## 对照追问', '旧回答', comparisonMarker, '## 书内追问', '新理解', readerAnswerMarker].join('\n\n'), {}, html => {
    assert(html.includes('旧回答')); assert(html.includes('新理解'));
    assert(!html.includes('readingbook-comparison')); assert(!html.includes('readingbook-reader-answer'));
  });
check('knowledge-marker-examples-and-malformed-ids-remain-readable',
  ['`' + readerAnswerMarker + '`', '```\n' + comparisonMarker + '\n```', '<!-- readingbook-reader-answer: my-own-id -->'].join('\n\n'), {}, html => {
    assert(html.includes('readingbook-reader-answer: ' + uuid + '/' + uuid));
    assert(html.includes('readingbook-comparison: ' + uuid)); assert(html.includes('my-own-id'));
  });
check('adjacent-marker-interrupts-only-its-line', '前文。\n' + marker + '\n后文。', {}, html => {
  assert(!html.includes('conversation-message')); assert(html.includes('前文。')); assert(html.includes('后文。'));
});
check('fenced-code-marker-remains-visible', '```markdown\n' + marker + '\n```', {}, html => assert(html.includes('conversation-message') && html.includes('<code')));
check('inline-code-marker-remains-visible', '`' + marker + '`', {}, html => assert(html.includes('conversation-message') && html.includes('<code>')));
check('indented-code-marker-remains-visible', '    ' + marker, {}, html => assert(html.includes('conversation-message') && html.includes('<code>')));
check('blockquote-literal-marker-remains-visible', '> ' + marker, {}, html => assert(html.includes('conversation-message') && html.includes('<blockquote>')));
check('list-literal-marker-remains-visible', '- ' + marker, {}, html => assert(html.includes('conversation-message') && html.includes('<li>')));
check('ordinary-user-comment-remains-literal', '<!-- 自己的注释 -->', {}, html => assert(html.includes('自己的注释') && html.includes('&lt;!--')));
check('inline-marker-in-prose-remains-literal', '请看 ' + marker + ' 的格式', {}, html => assert(html.includes('conversation-message') && html.includes('的格式')));
check('invalid-marker-id-remains-visible', '<!-- conversation-message: <script> -->', {}, html => assert(html.includes('conversation-message') && !html.includes('<script>')));
check('oversize-marker-id-remains-visible', '<!-- conversation-message: ' + 'x'.repeat(129) + ' -->', {}, html => assert(html.includes('conversation-message')));
check('plain-source-reader-never-hides-host-shaped-text', marker, { plainText: true, sourceText: marker }, html => assert(html.includes('conversation-message') && html.includes('data-source-start="0"')));
const mapped = '前文。\n' + marker + '\n结尾 e\u0301 👩🏽‍💻。';
check('source-map-after-hidden-line-keeps-original-utf16-offset', mapped, { sourceText: mapped }, html => {
  assert(!html.includes('conversation-message')); assert(html.includes('data-source-start="' + mapped.indexOf('结尾') + '"'));
});
check('untrusted-html-stays-disabled', '<script>window.stolen=1</script>\n<img src="https://offline.invalid/x">', {}, html => {
  assert(!html.includes('<script>')); assert(!html.includes('<img ')); assert(html.includes('&lt;script&gt;'));
});
check('unrelated-link-label-and-url-stay-rendered', '[原文](readingbook://book/book-id/unit/u1)', {}, html => {
  assert(html.includes('readingbook://book/book-id/unit/u1')); assert(html.includes('原文'));
});
check('compact-citation-keeps-full-title-and-native-destination', '[1](readingbook://book/b/document/n "readingbook-citation:笔记：完整标题")', {}, html => {
  assert(html.includes('class="reference-citation"')); assert(html.includes('href="readingbook://book/b/document/n"'));
  assert(html.includes('title="笔记：完整标题（点击打开）"')); assert(html.includes('aria-label="查看笔记：完整标题，点击打开"'));
  assert(html.includes('>1</a>')); assert(!html.includes('>完整标题</a>'));
});
check('authored-reference-link-keeps-label-and-title', '[自己的名字](readingbook://book/b/document/n "自己的提示")', {}, html => {
  assert(!html.includes('reference-citation')); assert(html.includes('>自己的名字</a>')); assert(html.includes('title="自己的提示"'));
});
check('external-title-marker-is-not-compact-and-html-is-escaped', '[1](https://example.test "readingbook-citation:笔记：<script>bad</script>")', {}, html => {
  assert(!html.includes('class="reference-citation"')); assert(!html.includes('<script>')); assert(html.includes('&lt;script&gt;'));
});
const adjacent = '按**故事顺序（原文先后）**存的';
check('conversation-cjk-adjacent-strong-preserves-source-offsets', adjacent,
  { readingContext: 'conversation', sourceText: adjacent }, html => {
    assert(html.includes('<strong><span data-source-start="3" data-source-end="13">故事顺序（原文先后）</span></strong>'));
    assert(!html.includes('**'));
  });
check('companion-cjk-quote-and-terminal-punctuation', '见**「说明」**之后，再读**原文。**随后继续。',
  { readingContext: 'companion' }, html => assert(html.includes('见<strong>「说明」</strong>之后，再读<strong>原文。</strong>随后继续。')));
check('conversation-cjk-astral-neighbor-and-separate-spans', '𠮷**（乙）**𠮷**「丁」**戊',
  { readingContext: 'conversation' }, html => assert(html.includes('𠮷<strong>（乙）</strong>𠮷<strong>「丁」</strong>戊')));
check('authored-book-markdown-keeps-standard-delimiters', adjacent,
  { readingContext: 'source' }, html => { assert(html.includes(adjacent)); assert(!html.includes('<strong>')); });
check('conversation-escaped-stars-code-and-unpaired-stars-stay-literal', '甲\\*\\*（乙）\\*\\*丙\n\n`甲**（乙）**丙`\n\n甲**（未闭合）乙\n\n```\n甲**（乙）**丙\n```',
  { readingContext: 'conversation' }, html => {
    assert(!html.includes('<strong>')); assert(html.includes('<code>甲**（乙）**丙</code>'));
    assert(html.includes('甲**（未闭合）乙'));
  });
check('conversation-latin-emphasis-boundaries-stay-standard', 'ab**(cd)**ef **plain**',
  { readingContext: 'conversation' }, html => assert(html.includes('ab**(cd)**ef <strong>plain</strong>')));
const output = path.resolve(root, process.argv[2] || 'logs/ci-markdown-bridge/provenance/result.json');
assert(output.startsWith(path.join(root, 'logs') + path.sep), 'Evidence must stay in workspace/logs');
assert(!fs.existsSync(output), 'Keep old results; choose a fresh output file');
fs.mkdirSync(path.dirname(output), { recursive: true });
const report = { status: results.every(x => x.passed) ? 'passed' : 'failed', checkCount: results.length, rendererSHA256: crypto.createHash('sha256').update(fs.readFileSync(renderer)).digest('hex'), vendorSHA256: crypto.createHash('sha256').update(fs.readFileSync(vendor)).digest('hex'), actualShippedRenderer: true, actualWebKit: false, checks: results };
fs.writeFileSync(output, JSON.stringify(report, null, 2) + '\n');
console.log('READINGBOOK_MARKDOWN_PROVENANCE ' + JSON.stringify({ ...report, checks: results.map(({name, passed}) => ({name, passed})) }));
if (report.status !== 'passed') process.exitCode = 1;
