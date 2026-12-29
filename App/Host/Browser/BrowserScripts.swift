import Foundation

/// The JavaScript an agent's browser runs. Reading the page and finding
/// elements run in Diffs’ own content world, so the page can't see or
/// change the element references they keep; the console and network hooks
/// run in the page's world, where its errors and requests happen.
nonisolated enum BrowserScripts {
    static let consoleHandler = "diffsConsole"
    static let networkHandler = "diffsNetwork"

    /// Notes when the page last changed, so actions can wait for it to settle.
    /// Runs in Diffs’ world at document start.
    static let changes = """
        globalThis.__diffsChanged = Date.now();
        new MutationObserver(() => { globalThis.__diffsChanged = Date.now(); })
          .observe(document, { subtree: true, childList: true, attributes: true, characterData: true });
        """

    /// Milliseconds since the page last changed.
    static let quietFor = "return Date.now() - (globalThis.__diffsChanged || 0);"

    private static let visibility = """
        const visible = el => el.checkVisibility({ visibilityProperty: true, opacityProperty: true });
        """

    /// Outlines the page as roles and names, one element per line, giving
    /// each element an agent can act on a reference such as `e12`. Takes
    /// `maxLength` and `viewportOnly`; returns `{outline, truncated, above, below}`.
    static let snapshot = """
        \(visibility)
        const refs = new Map();
        globalThis.__diffsRefs = refs;
        const lines = [];
        let length = 0, truncated = false, nextRef = 1, above = 0, below = 0;

        const clean = (text, max = 100) => {
          const t = (typeof text === 'string' ? text : '').replace(/\\s+/g, ' ').trim();
          return t.length > max ? t.slice(0, max - 1) + '…' : t;
        };
        const quote = (text) => JSON.stringify(text);
        const emit = (depth, line) => {
          if (truncated) return;
          const text = '  '.repeat(depth) + '- ' + line;
          if (length + text.length > maxLength) { truncated = true; return; }
          length += text.length + 1;
          lines.push(text);
        };
        // Text beside other content merges into one line per run.
        let lastText = null;
        const emitText = (depth, text) => {
          if (!text || truncated) return;
          if (lastText && lastText.depth === depth && lastText.index === lines.length - 1) {
            const merged = clean(lastText.text + ' ' + text, 300);
            length += merged.length - lastText.text.length;
            lines[lastText.index] = '  '.repeat(depth) + '- text: ' + merged;
            lastText.text = merged;
            return;
          }
          emit(depth, 'text: ' + clean(text, 300));
          if (!truncated) lastText = { depth, index: lines.length - 1, text: clean(text, 300) };
        };

        // Where a node is against the visible part of the page: -1 above or left, 1 below or right, 0 on screen.
        const parent = n => n.assignedSlot || n.parentElement || n.getRootNode().host;
        const place = (node) => {
          const win = node.ownerDocument.defaultView;
          let r;
          if (node.nodeType === Node.TEXT_NODE) {
            const range = node.ownerDocument.createRange();
            range.selectNodeContents(node);
            r = range.getBoundingClientRect();
          } else {
            r = node.getBoundingClientRect();
          }
          if (r.bottom <= 0 || r.right <= 0) return -1;
          if (r.top >= win.innerHeight || r.left >= win.innerWidth) return 1;
          // A nested scroll pane can hide a control whose box still lies inside the window.
          if (node.nodeType === Node.ELEMENT_NODE && win.getComputedStyle(node).position === 'fixed') return 0;
          for (let el = parent(node); el; el = parent(el)) {
            const style = win.getComputedStyle(el);
            if (style.display === 'contents') continue;
            if (style.overflowX !== 'visible' || style.overflowY !== 'visible') {
              const clip = el.getBoundingClientRect();
              if (style.overflowY !== 'visible' && r.bottom <= clip.top) return -1;
              if (style.overflowY !== 'visible' && r.top >= clip.bottom) return 1;
              if (style.overflowX !== 'visible' && r.right <= clip.left) return -1;
              if (style.overflowX !== 'visible' && r.left >= clip.right) return 1;
            }
            if (style.position === 'fixed') break;
          }
          return 0;
        };

        const inputRole = (el) => {
          switch ((el.getAttribute('type') || 'text').toLowerCase()) {
            case 'hidden': return null;
            case 'button': case 'submit': case 'reset': case 'image': return 'button';
            case 'file': return 'filechooser';
            case 'checkbox': return el.getAttribute('switch') !== null ? 'switch' : 'checkbox';
            case 'radio': return 'radio';
            case 'range': return 'slider';
            case 'number': return 'spinbutton';
            case 'search': return 'searchbox';
            default: return el.list ? 'combobox' : 'textbox';
          }
        };
        const implicitRole = (el) => {
          switch (el.localName) {
            case 'a': case 'area': return el.hasAttribute('href') ? 'link' : null;
            case 'button': case 'summary': return 'button';
            case 'input': return inputRole(el);
            case 'textarea': return 'textbox';
            case 'select': return el.multiple || el.size > 1 ? 'listbox' : 'combobox';
            case 'option': return 'option';
            case 'h1': case 'h2': case 'h3': case 'h4': case 'h5': case 'h6': return 'heading';
            case 'img': return el.getAttribute('alt') === '' ? null : 'img';
            case 'nav': return 'navigation';
            case 'main': return 'main';
            case 'header': return el.closest('article, aside, main, nav, section') ? null : 'banner';
            case 'footer': return el.closest('article, aside, main, nav, section') ? null : 'contentinfo';
            case 'aside': return 'complementary';
            case 'form': return 'form';
            case 'dialog': return 'dialog';
            case 'ul': case 'ol': return 'list';
            case 'li': return 'listitem';
            case 'table': return 'table';
            case 'tr': return 'row';
            case 'th': return 'columnheader';
            case 'td': return 'cell';
            case 'iframe': return 'iframe';
            case 'canvas': return 'canvas';
            case 'video': return 'video';
            default: return el.isContentEditable && !el.parentElement?.isContentEditable ? 'textbox' : null;
          }
        };
        const actionable = new Set(['link', 'button', 'textbox', 'searchbox', 'checkbox', 'radio', 'switch', 'combobox', 'filechooser',
          'listbox', 'option', 'slider', 'spinbutton', 'tab', 'menuitem', 'menuitemcheckbox', 'menuitemradio', 'treeitem', 'canvas', 'video']);
        // Roles whose name is their text, so their children aren't listed again.
        const namedByContent = new Set(['link', 'button', 'heading', 'tab', 'menuitem', 'menuitemcheckbox',
          'menuitemradio', 'option', 'treeitem', 'cell', 'columnheader', 'listitem', 'clickable', 'switch', 'checkbox', 'radio']);
        const interactiveSelector = 'a[href], button, input, select, textarea, [role=button], [role=link], [contenteditable=""], [contenteditable=true], [tabindex]:not([tabindex="-1"])';
        const leafRoles = new Set(['textbox', 'searchbox', 'combobox', 'img', 'slider', 'spinbutton', 'filechooser', 'canvas', 'video']);

        const name = (el, role) => {
          const labelledBy = el.getAttribute('aria-labelledby');
          if (labelledBy) {
            const text = labelledBy.split(/\\s+/).map(id => el.ownerDocument.getElementById(id)?.textContent || '').join(' ');
            if (clean(text)) return clean(text);
          }
          const label = el.getAttribute('aria-label');
          if (clean(label)) return clean(label);
          if (el.localName === 'img' || (el.localName === 'input' && el.type === 'image')) return clean(el.getAttribute('alt') || el.getAttribute('title'));
          if (['input', 'textarea', 'select'].includes(el.localName)) {
            // A label wrapping its control names it by its own text, not the control's.
            const labels = [...(el.labels || [])].map(l => [...l.childNodes]
              .filter(n => n !== el && !(n.nodeType === Node.ELEMENT_NODE && n.contains(el))).map(n => n.textContent).join(' ')).join(' ');
            if (clean(labels)) return clean(labels);
            if (['button', 'submit', 'reset'].includes(el.type)) return clean(el.value || el.type);
            return clean(el.getAttribute('placeholder') || el.getAttribute('title'));
          }
          if (role === 'iframe') return clean(el.getAttribute('title') || el.getAttribute('src'));
          if (namedByContent.has(role) && !el.querySelector(interactiveSelector)) return clean(el.innerText || el.textContent);
          return clean(el.getAttribute('title'));
        };

        const states = (el, role) => {
          const out = [];
          if (role === 'heading') out.push('level=' + (el.getAttribute('aria-level') || el.localName.slice(1)));
          const checked = el.getAttribute('aria-checked') ?? (['checkbox', 'radio', 'switch'].includes(role) && el.localName === 'input' ? String(el.checked) : null);
          if (checked === 'true') out.push('checked'); else if (checked === 'mixed') out.push('mixed');
          if (el.disabled || el.getAttribute('aria-disabled') === 'true') out.push('disabled');
          const expanded = el.getAttribute('aria-expanded');
          if (expanded) out.push('expanded=' + expanded);
          if (el.getAttribute('aria-selected') === 'true' || (el.localName === 'option' && el.selected)) out.push('selected');
          if (el.getAttribute('aria-current') && el.getAttribute('aria-current') !== 'false') out.push('current');
          if (el.getAttribute('aria-invalid') === 'true' || (el.willValidate && el.validity && !el.validity.valid && el.matches(':user-invalid'))) out.push('invalid');
          if (el.required || el.getAttribute('aria-required') === 'true') out.push('required');
          if (el === el.ownerDocument.activeElement && el.localName !== 'body') out.push('focused');
          if (['textbox', 'searchbox', 'combobox', 'spinbutton', 'slider'].includes(role)) {
            if (el.localName === 'select') {
              out.push('value=' + quote(clean([...el.selectedOptions].map(o => o.text).join(', '))));
            } else if (el.type === 'password') {
              if (el.value) out.push('value=' + quote('•'.repeat(Math.min(el.value.length, 8))));
            } else {
              const value = el.isContentEditable ? el.innerText : el.value;
              if (value) out.push('value=' + quote(clean(value, 200)));
            }
          }
          if (role === 'filechooser' && el.files?.length) out.push('files=' + quote([...el.files].map(f => f.name).join(', ')));
          if (role === 'link') {
            const href = el.getAttribute('href') || '';
            if (href && !href.startsWith('javascript:')) out.push('href=' + quote(clean(href, 120)));
          }
          return out;
        };

        const skipped = new Set(['script', 'style', 'noscript', 'template', 'head', 'meta', 'link', 'svg', 'audio', 'br', 'hr']);

        const children = (node) => {
          if (node.localName === 'slot') return node.assignedNodes({ flatten: true });
          if (node.shadowRoot) return node.shadowRoot.childNodes;
          return node.childNodes;
        };

        // A label's text already names its control, so only its elements are listed.
        const walk = (node, depth, skipText = false) => {
          for (const child of children(node)) {
            if (truncated) return;
            if (child.nodeType === Node.TEXT_NODE) {
              if (skipText || !child.textContent.trim()) continue;
              if (viewportOnly && place(child) !== 0) continue;
              emitText(depth, clean(child.textContent, 300));
              continue;
            }
            if (child.nodeType !== Node.ELEMENT_NODE) continue;
            const el = child;
            if (skipped.has(el.localName) && !(el.localName === 'svg' && el.getAttribute('aria-label'))) continue;
            if (el.getAttribute('aria-hidden') === 'true' || el.hidden) continue;
            if (!visible(el)) {
              // display:contents and slots have no box, but their children do.
              const style = getComputedStyle(el);
              if (style.display === 'contents' || style.visibility === 'hidden') {
                walk(el, depth, skipText || style.visibility === 'hidden');
              }
              continue;
            }
            let role = el.getAttribute('role')?.split(' ')[0] || implicitRole(el);
            if (role === 'presentation' || role === 'none') role = null;
            if (el.localName === 'svg') role = 'img';
            // Page code often makes plain elements clickable; a pointer
            // cursor that starts on this element shows it.
            if (!role && el.localName !== 'label' && getComputedStyle(el).cursor === 'pointer'
                && (!el.parentElement || getComputedStyle(el.parentElement).cursor !== 'pointer')) role = 'clickable';
            if (!role) { walk(el, depth, skipText || (el.localName === 'label' && !!el.control)); continue; }

            const label = name(el, role);
            const isActionable = actionable.has(role) || role === 'clickable' || role === 'iframe';
            const leaf = (namedByContent.has(role) && label && !el.querySelector(interactiveSelector))
              || leafRoles.has(role) || el.localName === 'select';
            if (viewportOnly && (leaf || isActionable)) {
              const where = place(el);
              if (where !== 0) {
                if (isActionable) { if (where < 0) above++; else below++; }
                if (!leaf && role !== 'iframe') walk(el, depth);
                continue;
              }
            }
            let line = role + (label ? ' ' + quote(label) : '');
            const extra = states(el, role);
            if (isActionable) {
              const ref = 'e' + nextRef++;
              refs.set(ref, el);
              extra.push('ref=' + ref);
            }
            if (extra.length) line += ' [' + extra.join('] [') + ']';
            if (role === 'iframe') {
              let doc = null;
              try { doc = el.contentDocument; } catch {}
              emit(depth, line + (doc ? '' : ' (another site; not readable)'));
              if (doc?.body) walk(doc.body, depth + 1);
              continue;
            }
            emit(depth, line);
            if (leaf || truncated) continue;
            const index = lines.length - 1;
            walk(el, depth + 1);
            // A layout container with nothing in it says nothing.
            if (lines.length - 1 === index && !label && !extra.length) {
              length -= lines.pop().length + 1;
              lastText = null;
            }
          }
        };

        walk(document.body || document.documentElement, 0);
        return { outline: lines.join('\\n'), truncated, above, below };
        """

    private static let hitTest = """
        \(visibility)
        const blockedAt = (el, x, y) => {
          if (el.closest(':disabled, [aria-disabled=true], [inert]')) return 'is disabled';
          if (!visible(el)) return 'is hidden';
          const hit = el.getRootNode().elementFromPoint(x, y);
          if (!hit) return 'is outside the visible page';
          if (!el.contains(hit)) return 'is covered by <' + hit.localName + (hit.id ? '#' + hit.id : '') + '>';
          return null;
        };
        """

    /// Finds the element by `ref` from the latest snapshot or a CSS
    /// `selector`, scrolls it into view, and returns where it is in the
    /// visible page: `{x, y, width, height, blocked}`.
    static let locate = """
        let el;
        if (ref) {
          el = globalThis.__diffsRefs?.get(ref);
          if (!el) throw new Error(`No element ${ref} on this page: take a new snapshot.`);
          if (!el.isConnected) throw new Error(`${ref} is no longer on the page: take a new snapshot.`);
        } else {
          el = document.querySelector(selector);
          if (!el) throw new Error(`Nothing matches ${selector}.`);
        }
        el.scrollIntoView({ block: 'center', inline: 'center', behavior: 'instant' });
        \(hitTest)
        const r = el.getBoundingClientRect();
        let x = r.left, y = r.top, blocked = null;
        // Check the hit in the element's own tree, and again at each
        // enclosing frame. An overlay in the outer document counts too.
        for (let node = el; node; ) {
          blocked ||= blockedAt(node, x + r.width / 2, y + r.height / 2);
          node = node.ownerDocument.defaultView.frameElement;
          if (node) {
            const f = node.getBoundingClientRect();
            x += f.left + node.clientLeft; y += f.top + node.clientTop;
          }
        }
        return { x, y, width: r.width, height: r.height, blocked };
        """

    /// What clicks and keys can't do well: choosing `<select>` options,
    /// selecting a field's text before it's replaced, opening a hidden file
    /// chooser, hovering and dragging by page events. Takes `action`, the
    /// element by `ref` or `selector`, `values`, and for drag `to` by
    /// `toRef` or `toSelector`. Returns a note or null.
    static let helper = """
        const find = (r, s) => {
          const el = r ? globalThis.__diffsRefs?.get(r) : (s ? document.querySelector(s) : null);
          if (!el?.isConnected && (r || s)) throw new Error(`No element ${r || s}: take a new snapshot.`);
          return el;
        };
        const el = find(ref, selector);
        const view = (t) => t.ownerDocument.defaultView;
        const center = (t) => { const r = t.getBoundingClientRect(); return { clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 }; };
        const fire = (t, type, init) => {
          const Ctor = type.startsWith('pointer') ? view(t).PointerEvent : type.startsWith('drag') || type === 'drop' ? view(t).DragEvent : view(t).MouseEvent;
          t.dispatchEvent(new Ctor(type, { bubbles: !type.endsWith('enter') && !type.endsWith('leave'), cancelable: true, composed: true,
            view: view(t), pointerId: 1, pointerType: 'mouse', isPrimary: true, ...init }));
        };
        switch (action) {
        case 'select': {
          if (el.localName !== 'select') throw new Error('select works on a <select>; click a custom dropdown open, then click its option.');
          if (!el.multiple && values.length !== 1) throw new Error('Choose one value for this select.');
          const options = [...el.options];
          const wanted = values.map(value => {
            const option = options.find(o => o.value === value) || options.find(o => o.label.trim() === value);
            if (!option) throw new Error('No option ' + JSON.stringify(value) + '. Options: ' + options.map(o => JSON.stringify(o.label)).join(', '));
            if (option.matches(':disabled, [aria-disabled=true]')) throw new Error('Option ' + value + ' is disabled.');
            return option;
          });
          el.focus();
          if (el.matches(':disabled, [aria-disabled=true]') || !el.isConnected) throw new Error('The select is no longer available.');
          for (const o of options) o.selected = wanted.includes(o);
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return null;
        }
        case 'openFileChooser': {
          const input = el.localName === 'input' && el.type === 'file' ? el : el.querySelector('input[type=file]');
          if (!input) return 'none';
          if (input.matches(':disabled, [aria-disabled=true]')) throw new Error('The file input is disabled.');
          input.click();
          return 'opened';
        }
        case 'contextmenu': {
          const at = center(el);
          fire(el, 'pointerdown', { ...at, button: 2, buttons: 2 });
          fire(el, 'mousedown', { ...at, button: 2, buttons: 2 });
          fire(el, 'pointerup', { ...at, button: 2 });
          fire(el, 'mouseup', { ...at, button: 2 });
          fire(el, 'contextmenu', { ...at, button: 2 });
          return null;
        }
        case 'checkFocus':
        case 'selectText':
        case 'caretToEnd': {
          // A cancelled mousedown can leave the previous field focused. Check
          // the hit in each focused document or shadow root before sending keys.
          let root = document, field = root.activeElement;
          while (field) {
            if (point && !field.contains(root.elementFromPoint(point.x, point.y)))
              throw new Error('The field at that point did not take focus.');
            const child = field.shadowRoot || field.contentDocument;
            if (!child?.activeElement) break;
            if (point && child === field.contentDocument) {
              const frame = field.getBoundingClientRect();
              point.x -= frame.left + field.clientLeft;
              point.y -= frame.top + field.clientTop;
            }
            root = child;
            field = child.activeElement;
          }
          if (!field || (el && !el.contains(field) && !(field.isContentEditable && field.contains(el))))
            throw new Error('The requested field did not take focus.');
          if (field.readOnly || field.matches(':disabled, [aria-readonly=true]')) throw new Error('The field is read-only.');
          if (action === 'checkFocus' && (field.isContentEditable || field.select)) return null;
          if (field.isContentEditable) {
            const selection = field.ownerDocument.getSelection();
            selection.selectAllChildren(field);
            if (action === 'caretToEnd') selection.collapseToEnd();
          } else if (field.select) {
            if (action === 'selectText') field.select();
            else { try { field.setSelectionRange(field.value.length, field.value.length); } catch {} }
          } else throw new Error('No editable field has focus.');
          return null;
        }
        case 'hover': {
          const at = center(el);
          for (const type of ['pointerover', 'pointerenter', 'mouseover', 'mouseenter', 'pointermove', 'mousemove']) fire(el, type, at);
          return null;
        }
        case 'drag': {
          \(hitTest)
          const target = find(toRef, toSelector);
          const from = center(el), to = center(target);
          const blocked = blockedAt(target, to.clientX, to.clientY);
          if (blocked) throw new Error('The drop target ' + blocked + '.');
          const data = new DataTransfer();
          fire(el, 'pointerdown', { ...from, buttons: 1 });
          fire(el, 'mousedown', { ...from, buttons: 1 });
          fire(el, 'dragstart', { ...from, dataTransfer: data });
          const steps = 8;
          for (let i = 1; i <= steps; i++) {
            const at = { clientX: from.clientX + (to.clientX - from.clientX) * i / steps, clientY: from.clientY + (to.clientY - from.clientY) * i / steps, buttons: 1 };
            const over = el.ownerDocument.elementFromPoint(at.clientX, at.clientY) || target;
            fire(over, 'pointermove', at);
            fire(over, 'mousemove', at);
            fire(over, 'dragover', { ...at, dataTransfer: data });
          }
          fire(target, 'dragenter', { ...to, dataTransfer: data });
          fire(target, 'dragover', { ...to, dataTransfer: data });
          fire(target, 'drop', { ...to, dataTransfer: data });
          fire(el, 'dragend', { ...to, dataTransfer: data });
          fire(target, 'pointerup', to);
          fire(target, 'mouseup', to);
          return null;
        }
        }
        throw new Error(`Unknown action ${action}.`);
        """

    /// Whether the page meets what an agent waits for. Takes `text`,
    /// `textGone`, `selector` and `selectorGone`; returns true once all hold.
    static let check = """
        \(visibility)
        const body = document.body?.innerText || '';
        const matches = s => [...document.querySelectorAll(s)].some(el => {
          if (!visible(el)) return false;
          const r = el.getBoundingClientRect();
          return r.width > 0 && r.height > 0;
        });
        if (text && !body.includes(text)) return false;
        if (textGone && body.includes(textGone)) return false;
        if (selector && !matches(selector)) return false;
        if (selectorGone && matches(selectorGone)) return false;
        return true;
        """

    /// Tells Diffs about everything the page logs, its uncaught errors,
    /// what it fetches and what fails to load. Runs in the page's world.
    static let page = """
        (() => {
          // Every frame runs this, so request IDs carry the frame's own prefix.
          const frame = Math.random().toString(36).slice(2, 8);
          let next = 0;
          const nextID = (kind) => frame + '-' + kind + (++next);
          const post = (handler, message) => { try { window.webkit.messageHandlers[handler].postMessage(message); } catch {} };
          const describe = (parts) => parts.map(p => {
            if (typeof p === 'string') return p;
            if (p instanceof Error) return p.stack || String(p);
            try { return JSON.stringify(p); } catch { return String(p); }
          }).join(' ').slice(0, 2000);
          for (const level of ['log', 'info', 'warn', 'error', 'debug']) {
            const original = console[level];
            console[level] = function (...parts) {
              post('\(consoleHandler)', { level: level === 'warn' ? 'warning' : level, text: describe(parts) });
              return original.apply(this, parts);
            };
          }
          addEventListener('error', e => {
            const t = e.target;
            if (t && t !== window && (t.src || t.href)) {
              post('\(networkHandler)', { phase: 'end', id: nextID('res'), method: 'GET', url: t.src || t.href, kind: t.localName, status: 0, error: 'failed to load' });
            } else {
              post('\(consoleHandler)', { level: 'error', text: (e.error?.stack || e.message) + (e.filename ? ` (${e.filename}:${e.lineno})` : '') });
            }
          }, true);
          addEventListener('unhandledrejection', e => post('\(consoleHandler)', { level: 'error', text: 'Unhandled rejection: ' + (e.reason?.stack || e.reason) }));

          const textual = (type) => !type || /json|text|xml|javascript|graphql|x-www-form-urlencoded/.test(type);
          const bodyText = (body) => {
            if (body == null) return null;
            if (typeof body === 'string') return body.slice(0, 4000);
            if (body instanceof URLSearchParams) return body.toString().slice(0, 4000);
            if (body instanceof FormData) return [...body.entries()].map(([k, v]) => k + '=' + (typeof v === 'string' ? v : '[file ' + v.name + ']')).join('&').slice(0, 4000);
            return '[' + (body.constructor?.name || 'binary') + ']';
          };
          // Set through callAsyncJavaScript arguments, never by evaluating a supplied string.
          let fetchRule;
          window.__diffsSetFetchRule = rule => { fetchRule = rule.action ? rule : null; };
          addEventListener('pagehide', () => { fetchRule = null; });
          const originalFetch = window.fetch;
          window.fetch = async function (input, init) {
            const id = nextID('f');
            const request = input instanceof Request ? input : null;
            const method = (init?.method || request?.method || 'GET').toUpperCase();
            const url = new URL(request ? request.url : String(input), document.baseURI).href;
            const rule = fetchRule && url.includes(fetchRule.match) && (!fetchRule.method || method === fetchRule.method) ? fetchRule : null;
            const kind = rule ? 'fetch-simulated-' + rule.action : 'fetch';
            const started = performance.now();
            post('\(networkHandler)', { phase: 'start', id, method, url, kind, requestBody: bodyText(init?.body) });
            try {
              const signal = init?.signal ?? request?.signal;
              if (rule) signal?.throwIfAborted();
              if (rule?.action === 'fail') throw new TypeError('Simulated network failure');
              const response = rule?.action === 'respond'
                ? new Response(method === 'HEAD' ? null : rule.body ?? null, {status: rule.status, headers: {'Content-Type': 'application/json'}})
                : await originalFetch.apply(this, arguments);
              if (rule?.action === 'delay') {
                await new Promise((resolve, reject) => {
                  const abort = () => { clearTimeout(timer); reject(signal.reason); };
                  const timer = setTimeout(() => { signal?.removeEventListener('abort', abort); resolve(); }, rule.delay);
                  signal?.addEventListener('abort', abort, {once: true});
                  if (signal?.aborted) abort();
                });
              }
              const type = response.headers.get('content-type') || '';
              const end = (responseBody) => post('\(networkHandler)', { phase: 'end', id, method, url, kind, status: response.status, type,
                duration: Math.round(performance.now() - started), responseBody });
              // The page gets the response as soon as it answers, so streamed bodies
              // reach it as they arrive. A copy of the start of a text body is read
              // alongside it for the log, and let go once it has enough.
              if (!textual(type) || !response.body) { end(null); return response; }
              // Cloned before the page can read the body.
              const reader = response.clone().body.pipeThrough(new TextDecoderStream()).getReader();
              (async () => {
                let text = '';
                try {
                  for (;;) {
                    const { done, value } = await reader.read();
                    if (done) break;
                    text += value;
                    if (text.length >= 8000) { reader.cancel().catch(() => {}); break; }
                  }
                } catch {}
                end(text.slice(0, 8000));
              })();
              return response;
            } catch (error) {
              post('\(networkHandler)', { phase: 'end', id, method, url, kind, status: 0, error: String(error), duration: Math.round(performance.now() - started) });
              throw error;
            }
          };
          const open = XMLHttpRequest.prototype.open, send = XMLHttpRequest.prototype.send;
          XMLHttpRequest.prototype.open = function (method, url) {
            this.__diffs = { id: nextID('x'), method: String(method).toUpperCase(), url: new URL(url, location.href).href };
            return open.apply(this, arguments);
          };
          XMLHttpRequest.prototype.send = function (body) {
            const info = this.__diffs;
            if (info) {
              const started = performance.now();
              post('\(networkHandler)', { phase: 'start', ...info, kind: 'xhr', requestBody: bodyText(body) });
              this.addEventListener('loadend', () => {
                const type = this.getResponseHeader('content-type') || '';
                let responseBody = null;
                if (textual(type) && (this.responseType === '' || this.responseType === 'text')) responseBody = String(this.responseText).slice(0, 8000);
                post('\(networkHandler)', { phase: 'end', ...info, kind: 'xhr', status: this.status, type,
                  duration: Math.round(performance.now() - started), responseBody, error: this.status === 0 ? 'network error' : null });
              });
            }
            return send.apply(this, arguments);
          };
          // Other loads, such as scripts, styles and images, that answered with an error.
          try {
            new PerformanceObserver(list => {
              for (const entry of list.getEntries()) {
                if (entry.initiatorType === 'fetch' || entry.initiatorType === 'xmlhttprequest') continue;
                if (entry.responseStatus >= 400) {
                  post('\(networkHandler)', { phase: 'end', id: nextID('r'), method: 'GET', url: entry.name, kind: entry.initiatorType, status: entry.responseStatus,
                    duration: Math.round(entry.duration) });
                }
              }
            }).observe({ type: 'resource', buffered: true });
          } catch {}
        })();
        """
}

extension BrowserScripts {
    /// Which ways whatever is at a point can scroll sideways: `left`, `right` or both.
    static let scrollsSideways = """
        let e = document.elementFromPoint(x, y);
        while (e?.shadowRoot) { const inner = e.shadowRoot.elementFromPoint(x, y); if (!inner || inner === e) break; e = inner; }
        const ways = new Set();
        for (; e; e = e.parentElement ?? e.getRootNode().host) {
            const isPage = e === document.scrollingElement;
            if (!isPage && !['auto', 'scroll'].includes(getComputedStyle(e).overflowX)) continue;
            if (e.scrollLeft > 0) ways.add('left');
            if (e.scrollLeft + e.clientWidth < e.scrollWidth - 1) ways.add('right');
        }
        return [...ways];
        """

    /// The pointer for a point of the page: what its styles ask for, or else
    /// a hand over a link and a beam over text, as WebKit picks them.
    static let cursor = """
        let e = document.elementFromPoint(x, y);
        while (e?.shadowRoot) { const inner = e.shadowRoot.elementFromPoint(x, y); if (!inner || inner === e) break; e = inner; }
        if (!e) return 'arrow';
        const asked = getComputedStyle(e).cursor.split(',').pop().trim();
        const named = {
            pointer: 'pointingHand', text: 'text', 'vertical-text': 'text', crosshair: 'crosshair', cell: 'crosshair', grab: 'openHand',
            grabbing: 'closedHand', move: 'openHand', 'not-allowed': 'notAllowed', 'no-drop': 'notAllowed', 'context-menu': 'contextualMenu',
            'ew-resize': 'resizeLeftRight', 'col-resize': 'resizeLeftRight', 'e-resize': 'resizeLeftRight', 'w-resize': 'resizeLeftRight',
            'ns-resize': 'resizeUpDown', 'row-resize': 'resizeUpDown', 'n-resize': 'resizeUpDown', 's-resize': 'resizeUpDown'
        };
        if (asked !== 'auto') return named[asked] ?? 'arrow';
        if (e.closest('a[href]')) return 'pointingHand';
        if (e.matches('textarea, input:not([type=button]):not([type=submit]):not([type=reset]):not([type=checkbox]):not([type=radio]):not([type=range]):not([type=color]):not([type=file])') || e.isContentEditable) return 'text';
        if (getComputedStyle(e).webkitUserSelect === 'none') return 'arrow';
        const range = document.caretRangeFromPoint(x, y);
        if (range?.startContainer.nodeType !== Node.TEXT_NODE) return 'arrow';
        const line = document.createRange();
        line.selectNodeContents(range.startContainer);
        for (const r of line.getClientRects()) if (x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) return 'text';
        return 'arrow';
        """
}
