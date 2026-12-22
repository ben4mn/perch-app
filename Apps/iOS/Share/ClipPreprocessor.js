// Safari runs this in the page before the share sheet opens "Add to Perch" (NSExtensionJavaScriptPreprocessingFile
// in the extension's Info.plist). It reads the page as the person sees it, so a page behind a sign-in is captured
// too. The extension gets the result as the item's NSExtensionJavaScriptPreprocessingResultsKey dictionary, and
// ClipEnvelope.Page(javaScriptResults:) reads it. Only text is returned, and every part is cut to a limit.
// The page's HTML goes too, whole or not at all: some sites refuse the Relay, and it then reads the article
// out of Safari's copy with Defuddle. A page over htmlLimit characters is left out (half a page reads worse).
var ClipPreprocessor = function () {};

ClipPreprocessor.prototype = {
  run: function (parameters) {
    var textLimit = 300000;
    var htmlLimit = 2000000;
    var valueLimit = 2000;
    var tagLimit = 40;
    var meta = {};
    var og = {};
    var metaCount = 0;
    var ogCount = 0;

    function clean(value, limit) {
      if (typeof value !== "string") { return ""; }
      value = value.trim();
      return value.length > limit ? value.slice(0, limit) : value;
    }

    var nodes = document.getElementsByTagName("meta");
    for (var i = 0; i < nodes.length; i++) {
      var node = nodes[i];
      var content = clean(node.getAttribute("content"), valueLimit);
      if (!content) { continue; }
      var property = clean(node.getAttribute("property"), 200);
      var name = clean(node.getAttribute("name"), 200).toLowerCase();
      if (property.indexOf("og:") === 0) {
        if (!(property in og) && ogCount < tagLimit) { og[property] = content; ogCount++; }
      } else {
        var key = name || property;
        if (key && !(key in meta) && metaCount < tagLimit) { meta[key] = content; metaCount++; }
      }
    }

    var selection = "";
    try { selection = clean(String(window.getSelection ? window.getSelection() : ""), 20000); } catch (e) {}
    var text = "";
    try { text = clean(document.body ? document.body.innerText : "", textLimit); } catch (e) {}
    var html = "";
    try {
      html = document.documentElement ? document.documentElement.outerHTML : "";
      if (typeof html !== "string" || html.length > htmlLimit) { html = ""; }
    } catch (e) { html = ""; }

    parameters.completionFunction({
      url: document.URL,
      title: clean(document.title, 1000),
      meta: meta,
      og: og,
      selection: selection,
      text: text,
      html: html
    });
  },

  finalize: function (parameters) {}
};

var ExtensionPreprocessingJS = new ClipPreprocessor();
