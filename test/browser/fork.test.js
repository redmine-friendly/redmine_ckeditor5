const assert = require('node:assert/strict');
const path = require('node:path');
const { test, before, after, beforeEach, afterEach } = require('node:test');
const { chromium } = require('playwright');

const root = path.resolve(__dirname, '../..');
let browser;
let page;
let errors;

before(async () => { browser = await chromium.launch(); });
after(async () => { await browser?.close(); });
beforeEach(async () => {
  page = await browser.newPage();
  errors = [];
  page.on('pageerror', error => errors.push(error.message));
  page.on('console', message => {
    if (message.type() === 'warning' || message.type() === 'error') errors.push(message.text());
  });
});
afterEach(async () => {
  await page.close();
  assert.deepEqual(errors, []);
});

const TEXTAREA = '<textarea id="notes" name="issue[notes]"></textarea>';
const FORM = `<form>${TEXTAREA}<div class="attachments_form"><input type="file" name="attachments[1][file]"></div></form>`;

async function create(body, options = {}) {
  await page.route('https://redmine.example/**', route => {
    const url = new URL(route.request().url());
    if (url.pathname === '/users') return route.fulfill({ json: [{ login: 'jnovak', name: 'Jan Novak' }] });
    if (url.pathname === '/issues') return route.fulfill({ json: [{ id: 42, label: 'Bug #42: Test' }] });
    if (url.pathname === '/uploads') {
      return route.fulfill({ json: { id: 12, token: '12.secret', filename: 'a.pdf', url: '/attachments/download/12/a.pdf' } });
    }
    return route.fulfill({ contentType: 'text/html', body: `<!doctype html><meta name="csrf-token" content="t">${body}` });
  });
  await page.goto('https://redmine.example/');
  await page.addStyleTag({ path: path.join(root, 'assets/stylesheets/editor.css') });
  await page.addScriptTag({ path: path.join(root, 'assets/javascripts/ckeditor5.js') });
  await page.addScriptTag({ path: path.join(root, 'assets/javascripts/integration.js') });
  await page.evaluate(options => RedmineCKEditor.replace('notes', {
    licenseKey: 'GPL',
    toolbar: { items: ['bold', 'insertFile'] },
    image: { toolbar: ['imageTextAlternative'] },
    redmineUpload: { uploadUrl: '/uploads', fileUploadUrl: '/uploads?kind=file' },
    ...options
  }), options);
}

const data = () => page.evaluate(() => RedmineCKEditor.editorFor('notes').getData());

function pastePdf() {
  return page.evaluate(() => {
    const transfer = new DataTransfer();
    transfer.items.add(new File(['%PDF'], 'a.pdf', { type: 'application/pdf' }));
    RedmineCKEditor.editorFor('notes').ui.getEditableElement()
      .dispatchEvent(new ClipboardEvent('paste', { clipboardData: transfer, bubbles: true, cancelable: true, composed: true }));
  });
}

for (const [typed, label, expected] of [['@jn', 'Jan Novak (@jnovak)', '@jnovak'], ['#4', 'Bug #42: Test', '#42']]) {
  test(`stores a picked ${typed[0]} mention as plain text`, async () => {
    await create(FORM, { redmineMentions: { usersUrl: '/users', issuesUrl: '/issues' } });
    await page.locator('.ck-editor__editable').click();
    await page.keyboard.type(typed, { delay: 30 });
    const item = page.locator('.redmine-mention-item', { hasText: label });
    await item.click();
    assert.equal((await data()).replace(/&nbsp;/g, ' ').replace(/ <\/p>/, '</p>'), `<p>${expected}</p>`);
  });
}

test('uploads a pasted document into the Redmine form', async () => {
  await create(FORM);
  await page.locator('.ck-editor__editable').click();
  await pastePdf();
  await page.waitForFunction(() => RedmineCKEditor.editorFor('notes').getData().includes('/attachments/download/12/a.pdf'));
  assert.equal(await page.evaluate(() => new FormData(document.querySelector('form')).get('attachments[ckeditor_12][token]')), '12.secret');
});

test('uploads a pasted document into a data-redmine-attachments host', async () => {
  await create(`<div id="host" data-redmine-attachments>${TEXTAREA}</div>`);
  await page.locator('.ck-editor__editable').click();
  await pastePdf();
  await page.waitForFunction(() => RedmineCKEditor.editorFor('notes').getData().includes('/attachments/download/12/a.pdf'));
  assert.equal(await page.locator('#host input[name="attachments[ckeditor_12][token]"]').inputValue(), '12.secret');
});

test('ignores a pasted document without an attachments target', async () => {
  await create(`<form>${TEXTAREA}</form>`);
  await page.locator('.ck-editor__editable').click();
  await pastePdf();
  assert.equal(await data(), '');
  assert.equal(await page.locator('.ck-toolbar .ck-button').count(), 1);
});

test('puts the toolbar below the text and keeps it hidden with the host', async () => {
  await create(FORM, { redmineToolbarLocation: 'bottom', language: 'cs' });
  const toolbar = await page.locator('.ck-toolbar').first().boundingBox();
  const editable = await page.locator('.ck-editor__editable').boundingBox();
  assert.ok(toolbar.y >= editable.y + editable.height - 1, 'toolbar is not below the text');
  assert.equal(await page.getByRole('button', { name: 'Tu\u010dn\u00e9', exact: true }).count(), 1);
  const radii = await page.evaluate(() => {
    const root = document.querySelector('.redmine-ckeditor-host').shadowRoot;
    const style = selector => getComputedStyle(root.querySelector(selector));
    return [style('.ck-editor__editable').borderTopLeftRadius, style('.ck-sticky-panel__content').borderBottomLeftRadius];
  });
  assert.notEqual(radii[0], '0px', 'theme radius token is missing');
  assert.equal(radii[1], radii[0]);
  await page.evaluate(() => { document.querySelector('.redmine-ckeditor-host').hidden = true; });
  assert.equal(await page.locator('.ck-toolbar').first().isVisible(), false);
});

test('a hidden editor does not stretch a flexible page column', async () => {
  const items = ['bold', 'italic', 'underline', 'strikethrough', 'numberedList', 'bulletedList', 'blockQuote', 'link', 'insertTable', 'undo', 'redo', 'fontColor', 'fontBackgroundColor'];
  await create(`<div style="display:flex;width:300px"><div id="column" style="flex:1"><div style="height:0;overflow:hidden;visibility:hidden">${TEXTAREA}</div></div></div>`, { toolbar: { items } });
  await page.waitForTimeout(100);
  assert.equal((await page.locator('#column').boundingBox()).width, 300);
});
