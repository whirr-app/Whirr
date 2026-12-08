import Foundation
import WebKit

extension ReadiumEPUBRenderer {
  /// ReadiumCSS sets alignment on the root and makes `body`, `p` and `li` inherit it, so a wrapper
  /// the publication aligns in between wins: Hachette's retail template justifies `div.galley-rw`
  /// around every chapter, making "Left" do nothing. This gives paragraphs and list items the
  /// reader's value directly. Publications that set paragraphs as `div`s justified by class
  /// (Hachette UK's `div.tx`, seen in Gilead) are reached through the `data-whirr-justified` mark
  /// that `publisherStyleNormaliser` puts on every block the publisher justified. The selectors
  /// carry ReadiumCSS's own guards, so the rules are inert while publisher styles are on or
  /// alignment is "Publisher default", and follow preference changes without Swift tracking.
  /// `:root:root` outranks Readium's rule whichever lands later.
  static let alignmentOverrideCSS = """
    :root:root[style*="readium-advanced-on"][style*="--USER__textAlign"] *:not(blockquote):not(figcaption) p,
    :root:root[style*="readium-advanced-on"][style*="--USER__textAlign"] li,
    :root:root[style*="readium-advanced-on"][style*="--USER__textAlign"] [data-whirr-justified] {
      text-align: var(--USER__textAlign) !important;
    }
    """

  /// Runs once the chapter's stylesheets are in, and again at `load` in case one arrived late
  /// (both passes are idempotent).
  ///
  /// - Font size: Readium scales text by setting the root's font size, but absolute keywords
  ///   (`small`, `x-large`...) resolve against the browser default, not the root, so text sized
  ///   with them ignores the reader's setting. Each is rewritten to the `rem` value WebKit renders
  ///   it at by default, which looks identical at 100% and scales with the root. `rem` rather than
  ///   `em` so nested keywords do not compound.
  /// - Alignment: marks every block whose used alignment is `justify` (see `alignmentOverrideCSS`).
  ///   Centred and right-aligned blocks are left alone, so titles and section breaks keep their
  ///   design. Inline elements are skipped because `text-align` does not apply to them.
  static let publisherStyleNormaliser = """
    var KEYWORD_REM = { 'xx-small': '0.5625rem', 'x-small': '0.625rem', 'small': '0.8125rem',
      'medium': '1rem', 'large': '1.125rem', 'x-large': '1.5rem', 'xx-large': '2rem',
      'xxx-large': '3rem' };
    var INLINE = { A: 1, ABBR: 1, B: 1, BR: 1, CITE: 1, CODE: 1, EM: 1, I: 1, IMG: 1, MARK: 1,
      Q: 1, S: 1, SMALL: 1, SPAN: 1, STRONG: 1, SUB: 1, SUP: 1, U: 1 };
    function remSize(style) {
      var rem = KEYWORD_REM[style.fontSize];
      if (rem) { style.setProperty('font-size', rem, style.getPropertyPriority('font-size')); }
    }
    function fixRules(rules) {
      for (var i = 0; i < rules.length; i++) {
        if (rules[i].style) { remSize(rules[i].style); }
        if (rules[i].cssRules) { fixRules(rules[i].cssRules); }
      }
    }
    function normalise() {
      for (var s = 0; s < document.styleSheets.length; s++) {
        var sheet = document.styleSheets[s];
        if (sheet.ownerNode === ownStyle || (sheet.href || '').indexOf('readium-css') !== -1) { continue; }
        try { fixRules(sheet.cssRules); } catch (e) { /* cross-origin sheet: not readable */ }
      }
      var styled = document.querySelectorAll('[style*="font-size"]');
      for (var j = 0; j < styled.length; j++) { remSize(styled[j].style); }
      if (!document.body) { return; }
      var all = document.body.getElementsByTagName('*');
      for (var k = 0; k < all.length; k++) {
        var el = all[k];
        if (INLINE[el.tagName.toUpperCase()] || el.hasAttribute('data-whirr-justified')) { continue; }
        if (getComputedStyle(el).textAlign === 'justify') { el.setAttribute('data-whirr-justified', ''); }
      }
    }
    normalise();
    if (document.readyState !== 'complete') { window.addEventListener('load', normalise); }
    """

  /// Adds a stylesheet and a style normaliser and nothing else: no script message handler is
  /// registered here (see the `setupUserScripts` delegate method for why that matters).
  static func installUserStyles(into userContentController: WKUserContentController) {
    // A JSON string literal is a valid JavaScript string literal, which keeps the CSS's quotes and
    // newlines out of the script's syntax.
    guard
      let data = try? JSONEncoder().encode(alignmentOverrideCSS),
      let cssLiteral = String(data: data, encoding: .utf8)
    else { return }
    let source = """
      (function () {
        var ownStyle = document.createElement('style');
        ownStyle.textContent = \(cssLiteral);
        (document.head || document.documentElement).appendChild(ownStyle);
      \(publisherStyleNormaliser)
      })();
      """
    userContentController.addUserScript(
      WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
  }
}
