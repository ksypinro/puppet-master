// Decides which actions need the user's approval. It relies on what the page says about itself,
// so it guards against mistakes and simple tricks, not against a page that mislabels a button.

const ANY = /\b(pay|buy|purchase|order|check ?out|donate|bid|book|reserve|transfer|withdraw|deposit|send|submit|post|publish|reply|tweet|delete|remove|erase|discard|deactivate|confirm|approve|authori[sz]e|accept|agree|allow|subscribe|unsubscribe|sign ?up|register|merge|deploy|revoke|invite)\b/i;
const STRONG = /\b(pay|buy|purchase|donate|transfer|withdraw|send|delete|remove|erase|deactivate|confirm|approve|authori[sz]e|unsubscribe|revoke)\b/i;
// "Show order history" or "Open confirm dialog" only reveals something.
const REVEALS = /^(open|show|view|hide|see|read|learn|about|how|why|what|sort|filter|back|close|don.t|do not)\b/i;

/** Runs in the page. Describes the control that a click on this element would reach. */
export const describeElement = `(start) => {
  const up = node => node.parentElement || (node.getRootNode() instanceof ShadowRoot ? node.getRootNode().host : null);
  const selector = 'button,a,input,select,textarea,summary,label,[role=button],[role=link],[role=menuitem],[role=option],[role=tab],[role=checkbox],[role=radio],[role=switch],[contenteditable=""],[contenteditable=true],[contenteditable=plaintext-only]';
  let element = start;
  for (let node = start; node; node = up(node)) if (node.matches?.(selector)) { element = node; break; }
  if (element.localName === 'label' && element.control) element = element.control;
  const type = (element.type || '').toLowerCase(), role = element.getAttribute('role') || '';
  const labelled = (element.getAttribute('aria-labelledby') || '').split(/\\s+/).filter(Boolean).map(id => element.getRootNode().getElementById?.(id)?.innerText || '').join(' ');
  const pressable = ['button', 'submit', 'image', 'reset'].includes(type) && element.localName === 'input';
  const field = ['input', 'textarea', 'select'].includes(element.localName) && !pressable;
  const name = (element.getAttribute('aria-label') || labelled || (pressable ? element.value || element.alt || (type === 'submit' ? 'Submit' : '') : '') || (field ? element.labels?.[0]?.innerText || element.placeholder || element.name : element.innerText) || element.title || element.querySelector?.('img[alt]')?.alt || '').replace(/\\s+/g, ' ').trim().slice(0, 400);
  const form = element.form || element.closest?.('form');
  const autocomplete = (element.getAttribute('autocomplete') || '').toLowerCase();
  const searchLike = node => !!node && (node.type === 'search' || node.getAttribute('role') === 'searchbox' || /^(q|query|search|keyword|keywords|s)$/i.test(node.name || '') || /search|find|filter/i.test([node.getAttribute('aria-label'), node.placeholder].join(' ')));
  const editable = !!element.isContentEditable;
  const link = element.localName === 'a' && /^https?:/.test(element.href || '') && element.href.split('#')[0] !== location.href.split('#')[0];
  return {
    tag: element.localName, type, role, name, link,
    interactive: element !== start || element.matches?.(selector) || false,
    disabled: !!element.disabled || element.getAttribute('aria-disabled') === 'true',
    submits: !!form && (type === 'submit' || type === 'image') && ['button', 'input'].includes(element.localName),
    form: form ? { method: (form.getAttribute('method') || '').toLowerCase(), action: !!form.getAttribute('action'), search: form.getAttribute('role') === 'search' || !!form.closest('[role=search],search') || [...form.elements].some(searchLike) } : null,
    text: editable || element.localName === 'textarea' || (element.localName === 'input' && !pressable && !['checkbox', 'radio', 'range', 'color', 'file', 'hidden'].includes(type)),
    multiline: editable || element.localName === 'textarea',
    search: searchLike(element), combobox: role === 'combobox',
    secure: type === 'password' || /(^|\\s)(cc-|current-password|new-password|one-time-code)/.test(autocomplete),
  };
}`;

const submitsData = form => form.method === 'post' || form.method === 'dialog' || (!form.method && !form.action);

/** Returns a short reason when a click on this control needs approval, else null. */
export function clickReason(control) {
  if (control.submits && !control.form.search && submitsData(control.form)) return 'submits a form';
  const buttonLike = control.interactive && !control.text && control.tag !== 'select';
  if (!buttonLike && (control.text || control.tag === 'select' || control.name.length > 80)) return null;
  if (REVEALS.test(control.name)) return null;
  return (control.link ? STRONG : ANY).test(control.name) ? 'may have a lasting effect' : null;
}

/** Accepting a page's question can be the step that matters, for example "Delete this file?". */
export const questionReason = text => ANY.test(text) ? 'may have a lasting effect' : null;

/** Returns a reason when pressing this key with this element focused needs approval, else null. */
export function keyReason(key, control) {
  if (!control) return null;
  const last = key.split('+').pop();
  const enter = last === 'Enter' || last === 'NumpadEnter', space = last === 'Space' || last === ' ';
  if (!enter && !space) return null;
  if (!control.text) return control.interactive ? clickReason(control) : null;
  if (!enter || control.search || control.combobox) return null;
  if (/^Shift\+/.test(key) && control.multiline) return null;
  if (control.multiline) return 'may send what was typed';
  if (control.form) return !control.form.search && submitsData(control.form) ? 'submits a form' : null;
  return 'may send what was typed';
}
