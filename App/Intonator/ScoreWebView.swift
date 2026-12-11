import SwiftUI
import WebKit

/// Shows Verovio's SVG and draws the feedback on it: note colours, pitch arrows above the
/// staff, scoop hooks into noteheads, note names below, and the current note.
struct ScoreWebView: UIViewRepresentable {
    struct Overlay: Encodable, Equatable {
        var marks: [String: NoteMark]
        var names: [String: String]
        var current: String?
    }

    var svgPages: [String]
    var overlay: Overlay

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .white
        view.scrollView.backgroundColor = .white
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.update(view, pages: svgPages, state: overlay)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private var loadedPages: [String] = []
        private var pendingState: Overlay?
        private var appliedState: Overlay?
        private var isLoading = false

        func update(_ view: WKWebView, pages: [String], state: Overlay) {
            if pages != loadedPages {
                loadedPages = pages
                isLoading = true
                appliedState = nil
                pendingState = state
                view.loadHTMLString(Self.html(pages: pages), baseURL: nil)
                return
            }
            if isLoading {
                pendingState = state
            } else {
                apply(state, to: view)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            isLoading = false
            if let state = pendingState {
                pendingState = nil
                apply(state, to: webView)
            }
        }

        private func apply(_ state: Overlay, to view: WKWebView) {
            guard state != appliedState,
                  let data = try? JSONEncoder().encode(state),
                  let json = String(data: data, encoding: .utf8) else { return }
            let scroll = state.current != appliedState?.current
            appliedState = state
            view.evaluateJavaScript("applyState(\(json), \(scroll))", completionHandler: nil)
        }

        static func html(pages: [String]) -> String {
            """
            <!doctype html>
            <html><head>
            <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
            <style>
            html, body { margin: 0; padding: 0; background: #fff; -webkit-user-select: none; -webkit-touch-callout: none; }
            #score svg { width: 100%; height: auto; display: block; }
            g.note.g0 { fill: \(GradePalette.goodHex); color: \(GradePalette.goodHex); }
            g.note.g1 { fill: \(GradePalette.bitOffHex); color: \(GradePalette.bitOffHex); }
            g.note.g2 { fill: \(GradePalette.lotOffHex); color: \(GradePalette.lotOffHex); }
            g.note.gx { fill: \(GradePalette.skippedHex); color: \(GradePalette.skippedHex); }
            </style>
            </head><body>
            <div id="score">\(pages.joined(separator: "\n"))</div>
            <script>\(script)</script>
            </body></html>
            """
        }

        static let script = """
        const NS = 'http://www.w3.org/2000/svg';
        const COLORS = ['\(GradePalette.goodHex)', '\(GradePalette.bitOffHex)', '\(GradePalette.lotOffHex)'];
        function el(tag, attrs) {
          const e = document.createElementNS(NS, tag);
          for (const k in attrs) e.setAttribute(k, attrs[k]);
          e.setAttribute('class', 'imark');
          return e;
        }
        function staffLines(staff) {
          let top = Infinity, bottom = -Infinity;
          for (const p of staff.querySelectorAll(':scope > path')) {
            const b = p.getBBox();
            top = Math.min(top, b.y);
            bottom = Math.max(bottom, b.y + b.height);
          }
          return top < Infinity ? { top, bottom } : null;
        }
        // Measure before drawing anything: overlays live inside the staff and would grow its box.
        function geometry(note) {
          const head = note.querySelector('.notehead') || note;
          const hb = head.getBBox(), nb = note.getBBox();
          const staff = note.closest('.staff');
          const lines = staff ? staffLines(staff) : null;
          const w = hb.width > 0 ? hb.width : 100;
          return {
            hb, w, cx: hb.x + hb.width / 2, cy: hb.y + hb.height / 2,
            top: Math.min(lines ? lines.top : nb.y, nb.y),
            bottom: Math.max(lines ? lines.bottom : nb.y + nb.height, nb.y + nb.height),
            parent: note.parentNode
          };
        }
        function arrows(g, m) {
          const h = g.w * 0.7, hw = g.w * 0.45, color = COLORS[m.pitchLevel];
          for (let i = 0; i < m.pitchLevel; i++) {
            const b = g.top - g.w * 0.5 - i * (h + g.w * 0.2);
            const pts = m.pitchDir > 0
              ? `${g.cx - hw},${b} ${g.cx + hw},${b} ${g.cx},${b - h}`
              : `${g.cx - hw},${b - h} ${g.cx + hw},${b - h} ${g.cx},${b}`;
            g.parent.appendChild(el('polygon', { points: pts, fill: color }));
          }
        }
        // "!" = answered with another note (the arrows say too high or low), "2" = two strings sounded.
        function badges(g, m) {
          const y = g.top - g.w * 0.5 - m.pitchLevel * g.w * 0.9 - g.w * 0.3;
          const add = (text, x, color) => {
            const t = el('text', {
              x: x, y: y, 'font-size': g.w * 2, 'font-weight': 'bold', 'text-anchor': 'middle',
              fill: color, 'font-family': '-apple-system, Helvetica, sans-serif'
            });
            t.textContent = text;
            g.parent.appendChild(t);
          };
          if (m.wrong) add('!', g.cx, COLORS[2]);
          if (m.noise) add('2', g.cx + (m.wrong ? g.w * 1.4 : 0), COLORS[1]);
        }
        function hook(g, m) {
          const dir = m.scoopFrom > 0 ? -1 : 1;
          const x0 = g.hb.x - g.w * 1.4, y0 = g.cy + dir * g.w * 1.2, x1 = g.hb.x - g.w * 0.15;
          g.parent.appendChild(el('path', {
            d: `M ${x0} ${y0} Q ${g.hb.x - g.w * 0.9} ${g.cy} ${x1} ${g.cy}`,
            fill: 'none', stroke: COLORS[Math.max(1, m.scoopGrade)],
            'stroke-width': g.w * 0.16, 'stroke-linecap': 'round'
          }));
        }
        function label(g, text) {
          const t = el('text', {
            x: g.cx, y: g.bottom + g.w * 1.6, 'font-size': g.w * 1.1,
            'text-anchor': 'middle', fill: '#5F5E5A', 'font-family': '-apple-system, Helvetica, sans-serif'
          });
          t.textContent = text;
          g.parent.appendChild(t);
        }
        // The note to play next: a light grey highlight behind the note, not a colour, so it cannot be mistaken for a grade.
        function halo(g, note) {
          const pad = g.w * 0.75;
          g.parent.insertBefore(el('rect', {
            x: g.hb.x - pad, y: g.hb.y - pad, width: g.hb.width + 2 * pad, height: g.hb.height + 2 * pad, rx: pad,
            fill: '\(GradePalette.cursorFillHex)', stroke: '\(GradePalette.cursorStrokeHex)', 'stroke-width': g.w * 0.12
          }), note);
        }
        function applyState(state, scroll) {
          document.querySelectorAll('.imark').forEach(e => e.remove());
          document.querySelectorAll('g.note').forEach(n => n.classList.remove('g0', 'g1', 'g2', 'gx'));
          const marks = state.marks || {}, names = state.names || {};
          const geo = {};
          for (const id of new Set([...Object.keys(marks), ...Object.keys(names), ...(state.current ? [state.current] : [])])) {
            const note = document.getElementById(id);
            if (note) geo[id] = geometry(note);
          }
          for (const [id, m] of Object.entries(marks)) {
            const g = geo[id];
            if (!g) continue;
            document.getElementById(id).classList.add(m.grade < 0 ? 'gx' : 'g' + m.grade);
            if (m.pitchLevel > 0) arrows(g, m);
            if (m.scoopFrom !== 0) hook(g, m);
            if (m.wrong || m.noise) badges(g, m);
          }
          for (const [id, text] of Object.entries(names)) {
            if (geo[id]) label(geo[id], text);
          }
          if (state.current) {
            const note = document.getElementById(state.current);
            if (note) {
              if (geo[state.current]) halo(geo[state.current], note);
              if (scroll) note.scrollIntoView({ block: 'center', behavior: 'smooth' });
            }
          }
        }
        """
    }
}
