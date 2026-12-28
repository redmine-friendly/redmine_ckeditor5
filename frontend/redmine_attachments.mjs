export const ATTACHMENTS_INPUT = '.attachments_form input[type="file"][name^="attachments["]';

export function attachmentsTarget(element) {
  if (!element?.closest) return null;
  const host = element.closest('[data-redmine-attachments]');
  if (host) return host;
  const form = element.closest('form');
  return form && form.querySelector(ATTACHMENTS_INPUT) ? form : null;
}

// The editor source lives in a shadow root, where closest() cannot reach the
// Redmine form. The integration passes the original textarea in the config.
export function editorAttachmentsTarget(editor) {
  return attachmentsTarget(editor.config.get('redmineUpload.sourceElement'));
}
