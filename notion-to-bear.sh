#!/bin/zsh
# Paste this file into the macOS Shortcuts “Run Shell Script” action (shell: zsh).
# Input: copy the article body in Notion for its original link labels.
# A Notion page URL or ID can also be passed as the first argument or copied as plain text.
# Output: the article Markdown on stdout. In Shortcuts, send it to “Copy to Clipboard”.
# Requirements: PicGo-Server on 127.0.0.1:36677. On first run, paste the Notion Token
# from Passwords when prompted. A working token is stored in the local system keychain.
exec /usr/bin/osascript -l JavaScript - "$@" <<'JXA'
ObjC.import("Foundation");
ObjC.import("AppKit");
var app = Application.currentApplication();
app.includeStandardAdditions = true;

function shell(command) {
  return app.doShellScript(command, {alteringLineEndings: false});
}

function quote(value) {
  return "'" + String(value).replace(/'/g, "'\"'\"'") + "'";
}

// Send credentials through a pipe, keeping them out of command-line arguments.
function processWithInput(path, args, input) {
  var task = $.NSTask.alloc.init;
  var stdin = $.NSPipe.pipe;
  var stdout = $.NSPipe.pipe;
  task.launchPath = path;
  task.arguments = args;
  task.standardInput = stdin;
  task.standardOutput = stdout;
  task.standardError = $.NSFileHandle.fileHandleWithNullDevice;
  task.launch;
  stdin.fileHandleForWriting.writeData($(input).dataUsingEncoding($.NSUTF8StringEncoding));
  stdin.fileHandleForWriting.closeFile;
  var data = stdout.fileHandleForReading.readDataToEndOfFile;
  task.waitUntilExit;
  if (task.terminationStatus !== 0) throw new Error("本机命令运行失败。");
  return ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding));
}

function validToken(token) {
  return /^[A-Za-z0-9_.-]+$/.test(token);
}

function savedToken(account) {
  try {
    var token = shell("/usr/bin/security find-generic-password -s notion-bear-export" +
      (account ? " -a " + quote(account) : "") + " -w 2>/dev/null").trim();
    return validToken(token) ? token : "";
  } catch (_) {
    return "";
  }
}

function promptForToken() {
  var answer = app.displayDialog(
    "请从「密码」App 复制 Notion 集成 Token，再粘贴到这里。",
    {withTitle: "连接 Notion", defaultAnswer: "", hiddenAnswer: true,
      buttons: ["取消", "继续"], defaultButton: "继续", cancelButton: "取消"}
  );
  var token = answer.textReturned.trim();
  if (!validToken(token)) throw new Error("请输入 Notion 集成 Token。");
  return token;
}

function rememberToken(token) {
  try {
    processWithInput("/usr/bin/security", ["-i"],
      "add-generic-password -U -a notion -s notion-bear-export -w " + token + "\n");
  } catch (_) {
    // The export can continue even if saving the credential is unavailable.
  }
  if (savedToken("notion") !== token) {
    app.displayNotification("本次可继续导出，下次运行时会再次询问。",
      {withTitle: "无法在本机保存 Notion Token"});
  }
}

function pageID(input) {
  var url = input.trim();
  var parts = /^https:\/\/([^/?#]+)(\/[^?#]*)/i.exec(url);
  if (parts && /^(?:[\w-]+\.)*(?:notion\.com|notion\.so|notion\.site)$/i.test(parts[1])) {
    url = parts[2].replace(/\/+$/, "").split("/").pop();
  }
  var match = /(?:^|[-\/])([0-9a-f]{8}(?:-?[0-9a-f]{4}){3}-?[0-9a-f]{12})$/i.exec(url);
  if (!match || (url === input.trim() && match[1] !== url)) {
    throw new Error("请先复制 Notion 单篇文章的链接，或传入页面 ID。");
  }
  return match[1].replace(/-/g, "").toLowerCase();
}

function clipboardArticle() {
  var board = $.NSPasteboard.generalPasteboard;
  var input = ObjC.unwrap(board.stringForType($.NSPasteboardTypeString)) || "";
  var html = ObjC.unwrap(board.stringForType($.NSPasteboardTypeHTML)) || "";
  var type = "text/_notion-page-source-production";
  var pageSource = ObjC.unwrap(board.stringForType(type));
  if (!pageSource && html) {
    // Brave stores Notion-specific clipboard types in Chromium's UTF-16 custom-data container.
    var data = board.dataForType("org.chromium.web-custom-data");
    if (!data.isNil()) {
      var bytes = ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSISOLatin1StringEncoding));
      pageSource = chromiumClipboardValue(bytes || "", type);
    }
  }

  var id = "";
  try {
    var source = JSON.parse(pageSource || "{}");
    if (source.table === "block" && typeof source.id === "string") id = pageID(source.id);
  } catch (_) {}
  var notion = id || /<!--\s*notionvc\s*:/i.test(html);
  return {input: input, id: id, html: notion ? html : ""};
}

function chromiumClipboardValue(bytes, type) {
  var needle = type.split("").join("\0") + "\0";
  var index = bytes.indexOf(needle);
  if (index < 4 || index % 4 !== 0) return "";
  var offset = Math.ceil((index + needle.length) / 4) * 4;
  if (offset + 4 > bytes.length) return "";
  function lengthAt(start) {
    return bytes.charCodeAt(start) + bytes.charCodeAt(start + 1) * 256 +
      bytes.charCodeAt(start + 2) * 65536 + bytes.charCodeAt(start + 3) * 16777216;
  }
  if (lengthAt(index - 4) !== type.length) return "";
  var length = lengthAt(offset);
  var start = offset + 4;
  if (length > 2048 || start + length * 2 > bytes.length) return "";
  var value = "";
  for (var i = start; i < start + length * 2; i += 2) {
    value += String.fromCharCode(bytes.charCodeAt(i) + bytes.charCodeAt(i + 1) * 256);
  }
  return value;
}

function copiedLinkRuns(html) {
  if (!html) return [];
  var options = $.NSXMLDocumentTidyHTML | $.NSXMLNodeLoadExternalEntitiesNever;
  var doc = $.NSXMLDocument.alloc.initWithXMLStringOptionsError($(html), options, Ref());
  if (doc.isNil()) return [];
  var nodes = doc.nodesForXPathError("//p|//h1|//h2|//h3|//h4|//h5|//h6|//pre|//figure|//table|//hr|//img[not(ancestor::a)]", Ref());
  var runs = [];
  var run = [];
  function flush() {
    if (run.length) runs.push(run);
    run = [];
  }
  function visibleText(node) {
    return (ObjC.unwrap(node.stringValue) || "").replace(/[\u200B\u2060\uFEFF]/g, "").replace(/\s+/g, " ").trim();
  }
  for (var i = 0; i < Number(nodes.count); i++) {
    var node = nodes.objectAtIndex(i);
    if (ObjC.unwrap(node.name) !== "p") {
      flush();
      continue;
    }
    var anchors = node.nodesForXPathError(".//a[@href]", Ref());
    var count = Number(anchors.count);
    if (count === 1) {
      var anchor = anchors.objectAtIndex(0);
      var href = ObjC.unwrap(anchor.attributeForName("href").stringValue) || "";
      var label = visibleText(anchor);
      if (/^https?:\/\/[^\s<>]+$/i.test(href) && visibleText(node) === label) {
        run.push({url: href, label: label});
        continue;
      }
    }
    if (count || visibleText(node)) flush();
  }
  flush();
  return runs;
}

function requestPage(id, token, metadata) {
  var endpoint = "https://api.notion.com/v1/pages/" + id +
    (metadata ? "" : "/markdown?markdown_version=v2");
  var response;
  try {
    response = processWithInput("/usr/bin/curl",
      ["-q", "-sS", "--connect-timeout", "12", "--max-time", "45", "--config", "-",
        "-H", "Notion-Version: 2026-12-01", "-w", "\n%{http_code}", endpoint],
      'header = "Authorization: Bearer ' + token + '"\n');
  } catch (_) {
    throw new Error("无法连接 Notion API，请检查网络后重试。");
  }
  var separator = response.lastIndexOf("\n");
  return {status: response.slice(separator + 1).trim(), body: response.slice(0, separator)};
}

function getPage(id, copiedRuns) {
  var token = savedToken("notion") || savedToken("");
  var response = token && requestPage(id, token);
  if (!response || response.status === "401") {
    token = promptForToken();
    response = requestPage(id, token);
    if (response.status === "200") rememberToken(token);
  }
  if (response.status !== "200") {
    throw new Error("Notion 读取失败（HTTP " + response.status + "）。请检查 Token、页面链接和集成的读取权限。");
  }
  var page = JSON.parse(response.body);
  if (page.truncated || (page.unknown_block_ids || []).length) {
    throw new Error("Notion 返回的正文不完整。请确认页面中引用的内容也对集成开放。");
  }
  var markdown = typeof page.markdown === "string" && notionBody(page.markdown, function () {
    try {
      var meta = requestPage(id, token, true);
      if (meta.status !== "200") return "";
      var data = JSON.parse(meta.body);
      var properties = data.properties || {};
      var titleKey = Object.keys(properties).find(function (key) {
        return properties[key].type === "title";
      });
      var parts = titleKey ? properties[titleKey].title : data.title;
      return (parts || []).map(function (part) { return part.plain_text || ""; }).join("");
    } catch (_) {
      return "";
    }
  }, copiedRuns);
  if (!markdown) throw new Error("这篇 Notion 页面没有可导出的正文。");
  return markdown;
}

function notionInlineMarkdown(line) {
  return line.replace(/\\[\\<`]|(`+)(?!`).*?\1(?!`)|<(b|i|s)>(.*?)<\/\2>|<br\s*\/?>/gi,
    function (whole, code, tag, inner) {
      if (code || whole.charAt(0) === "\\") return whole;
      if (!tag) return " ";
      var marker = {b: "**", i: "*", s: "~~"}[tag.toLowerCase()];
      var text = notionInlineMarkdown(inner);
      return text.replace(/^(\s*)(\S(?:.*\S)?)(\s*)$/, "$1" + marker + "$2" + marker + "$3");
    });
}

function notionBody(markdown, readTitle, copiedRuns) {
  copiedRuns = copiedRuns || [];
  markdown = markdown.replace(/\r\n?/g, "\n");
  // A copied Markdown block can be escaped even after the empty Notion paragraphs are gone.
  var escapedLink = /^\[[^\r\n]+\]\\\(https?\\:[^\r\n]+\\\)\\$/m;
  if (/^\\#(?:\\?#){0,5}[ \t]+.*\\$/m.test(markdown) &&
      (/^\\<p\s*\/>\\$/m.test(markdown) || (/^\\$/m.test(markdown) && escapedLink.test(markdown)))) {
    markdown = markdown.replace(/\\$/gm, "").replace(/\\([!"#$%&'()*+,\-./:;<=>?@\[\]\\^_`{|}~])/g, "$1");
  }

  var fence = null;
  var lines = markdown.split("\n").map(function (text) {
    var marker = /^\s*(?:>\s*)?(`{3,}|~{3,})(.*)$/.exec(text);
    if (fence || marker) {
      if (!fence) fence = marker[1];
      else if (marker && marker[1][0] === fence[0] && marker[1].length >= fence.length &&
               !marker[2].trim()) fence = null;
      return {text: text, raw: text, code: true};
    }

    var raw = text;
    if (/^[ \t]*<p(?:[ \t]*\/>|>[ \t]*<\/p>)[ \t]*$/i.test(text)) text = "";
    var bookmark = /^([ \t]*(?:(?:>[ \t]*|[-+*][ \t]+|\d+[.)][ \t]+))*)<bookmark\b([^<>]*?)(?:\/>|>(.*?)<\/bookmark>)[ \t]*$/i.exec(text);
    if (bookmark) {
      var source = /\bsource="([^"]+)"/i.exec(bookmark[2]);
      var url = source && sourceURL(source[1]);
      if (url && /^https?:\/\/[^\s<>]+$/i.test(url)) {
        var label = ((bookmark[3] || "").trim() || url).replace(/[\\[\]]/g, "\\$&");
        text = bookmark[1] + "[" + label + "](" + url.replace(/\(/g, "%28").replace(/\)/g, "%29") + ")";
      }
    }

    text = text.replace(/^([ \t]*)<p>(.*?)<\/p>[ \t]*$/i, "$1$2");
    text = notionInlineMarkdown(text).replace(/(^|[^\\])((?:\\\\)*)\\[ \t]*$/, "$1$2");
    return {text: text, raw: raw, code: false, bookmark: Boolean(bookmark)};
  });

  function standaloneLink(text) {
    return /^([ \t]*(?:(?:>[ \t]*|[-+*][ \t]+|\d+[.)][ \t]+))*)\[((?:\\.|[^\]\\])*)\]\((<https?:\/\/[^\s<>]+>|https?:\/\/[^\s<>]+)\)([ \t]*)$/.exec(text);
  }

  function linkKey(url) {
    return sourceURL(url.replace(/^<|>$/g, "")).replace(/\\([!-\/:-@[-`{-~])/g, "$1")
      .replace(/\(/g, "%28").replace(/\)/g, "%29");
  }

  function hasLinkTitle(link) {
    var label = link[2].trim();
    return label !== "" && linkKey(label) !== linkKey(link[3]);
  }

  // The duplicate copy can contain a title even when Notion renders the first as a bare bookmark.
  var linkTitles = new Map();
  lines.forEach(function (line) {
    var link = !line.code && standaloneLink(line.text);
    if (!link || !hasLinkTitle(link)) return;
    var url = linkKey(link[3]);
    var label = link[2].trim();
    var host = /^https?:\/\/([^/?:#]+)/i.exec(url);
    if (host && linkKey(label).toLowerCase().replace(/^www\./, "") ===
        host[1].toLowerCase().replace(/^www\./, "")) return;
    if (!linkTitles.has(url)) linkTitles.set(url, label);
    else if (linkTitles.get(url) !== label) linkTitles.set(url, null);
  });

  function blank(line) {
    return !line.code && !line.text.trim();
  }

  function propertiesEnd(index) {
    var end = index;
    while (end < lines.length && blank(lines[end])) end++;
    if (end === lines.length || lines[end].code) return index;

    var raw = lines[end].raw.trim();
    var xml = /^<(properties|property)(?=\s|\/?>)/i.exec(raw);
    if (xml) {
      if (/\/>$/.test(raw)) return end + 1;
      var close = new RegExp("<\\/" + xml[1] + ">\\s*$", "i");
      while (end < lines.length && !lines[end].code) {
        if (close.test(lines[end++].raw)) return end;
      }
      return index;
    }
    var fields = raw.split(/<br\s*\/?>/i);
    var field = /^[\p{L}\p{N}_][\p{L}\p{N} _.-]{0,30}[:：][ \t]*\S/iu;
    var known = /^(?:tags?|status|date|created(?: time)?|updated(?: time)?|标签|状态|日期|创建时间|更新时间)\s*[:：]/i;
    if (fields.length >= 2 && fields.every(function (value) { return field.test(value.trim()); }) &&
        fields.some(function (value) { return known.test(value.trim()); })) return end + 1;

    var first = end;
    while (end < lines.length && !lines[end].code && known.test(lines[end].raw.trim()) &&
           field.test(lines[end].raw.trim())) end++;
    return end - first >= 2 ? end : index;
  }

  function signature(line) {
    if (line.code) return "code:" + line.text;
    var text = line.text.replace(/[ \t]+$/, "");
    var image = /^([ \t]*)!\[((?:\\.|[^\]\\])*)\]\((.+)\)$/.exec(text);
    var imageTag = /^([ \t]*)<image\b[^<>]*?(?:\/>|>(.*?)<\/image>)$/.exec(text);
    if (image || imageTag) {
      var media = image || imageTag;
      return "image:" + media[1] + (media[2] || "");
    }
    var link = standaloneLink(text);
    return link ? "link:" + link[1] + linkKey(link[3]) : "text:" + text;
  }

  function sameBody(before, after) {
    before = before.filter(function (line) { return !blank(line); });
    after = after.filter(function (line) { return !blank(line); });
    var divider = /^(?:-{3,}|\*{3,}|_{3,})$/;
    if (after.length === before.length + 1 && !after[after.length - 1].code &&
        divider.test(after[after.length - 1].text.trim())) after.pop();
    return before.length >= 2 && before.length === after.length &&
      before.every(function (line, i) { return signature(line) === signature(after[i]); });
  }

  var title;
  var kept = [];
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i];
    var heading = !line.code && /^(?:#[ \t]+(.+?)(?:[ \t]+#+)?[ \t]*|<h1(?:\s[^>]*)?>(.*?)<\/h1>|<title>(.*?)<\/title>)\s*$/i.exec(line.text);
    if (heading) {
      var next = propertiesEnd(i + 1);
      var value = (heading[1] || heading[2] || heading[3] || "").replace(/[*`_~]/g, "").trim();
      var isEnvelope = Boolean(heading[3]) || next > i + 1;
      var atStart = kept.length === 0;
      if (!isEnvelope && (atStart || sameBody(kept, lines.slice(i + 1)))) {
        if (title === undefined) title = readTitle().replace(/[*`_~]/g, "").trim();
        isEnvelope = title !== "" && value === title;
      }
      if (isEnvelope) {
        if (!atStart && sameBody(kept, lines.slice(next))) break;
        i = next - 1;
        continue;
      }
    } else if (!line.code && /^<(?:properties|property)(?=\s|\/?>)/i.test(line.raw.trim())) {
      var end = propertiesEnd(i);
      if (end > i) {
        i = end - 1;
        continue;
      }
    }
    if (!blank(line) || (kept.length && !blank(kept[kept.length - 1]))) kept.push(line);
  }

  // Handle two identical full copies even when no title or properties separate them.
  var content = kept.filter(function (line) { return !blank(line); });
  var half = content.length / 2;
  if (half >= 3 && Math.floor(half) === half &&
      content.slice(0, half).every(function (line, i) {
        return line.text === content[i + half].text && line.code === content[i + half].code;
      })) {
    kept = kept.slice(0, kept.indexOf(content[half]));
  }

  while (kept.length && blank(kept[kept.length - 1])) kept.pop();
  var copiedLabels = new Map();
  var copiedRunsByURL = new Map();
  copiedRuns.forEach(function (run) {
    var key = JSON.stringify(run.map(function (item) { return linkKey(item.url); }));
    if (!copiedRunsByURL.has(key)) copiedRunsByURL.set(key, []);
    copiedRunsByURL.get(key).push(run);
    run.forEach(function (item) {
      var url = linkKey(item.url);
      copiedLabels.set(url, copiedLabels.has(url) ? null : item.label);
    });
  });

  var labelsByLine = new Map();
  var links = [];
  function matchCopiedRun() {
    if (!links.length) return;
    var key = JSON.stringify(links.map(function (item) { return item.url; }));
    var matches = copiedRunsByURL.get(key);
    if (matches && matches.length) {
      var run = matches.shift();
      var withLabel = new Set(run.filter(function (item) { return item.label; })
        .map(function (item) { return linkKey(item.url); }));
      run.forEach(function (item, index) {
        var url = linkKey(item.url);
        // The HTML sometimes carries an empty anchor beside a visible link to the same URL.
        labelsByLine.set(links[index].line, item.label || (withLabel.has(url) ? null : item.url));
      });
    }
    links = [];
  }

  kept.forEach(function (line) {
    if (blank(line)) return;
    var link = !line.code && standaloneLink(line.text);
    if (link) links.push({line: line, url: linkKey(link[3])});
    else matchCopiedRun();
  });
  matchCopiedRun();

  function markdownLabel(text) {
    return text.replace(/[\\[\]`*_~<>!&]/g, "\\$&");
  }

  var result = [];
  kept.forEach(function (line) {
    var link = !line.code && standaloneLink(line.text);
    var text = line.text;
    if (link) {
      var url = linkKey(link[3]);
      var label;
      if (labelsByLine.has(line)) {
        var copied = labelsByLine.get(line);
        if (copied === null) return;
        label = markdownLabel(copied);
      } else if (line.bookmark && !hasLinkTitle(link)) {
        var copiedTitle = copiedLabels.get(url);
        label = copiedTitle ? markdownLabel(copiedTitle) : linkTitles.get(url);
      }
      if (label) text = link[1] + "[" + label + "](" + link[3] + ")" + link[4];
    }
    if (!blank(line) || (result.length && !blank(result[result.length - 1]))) {
      result.push({text: text, code: line.code});
    }
  });
  while (result.length && blank(result[result.length - 1])) result.pop();
  return result.map(function (line) { return line.text; }).join("\n");
}

function sourceURL(value) {
  return value.replace(/&amp;/g, "&").replace(/\\([()])/g, "$1");
}

function isNotionFile(url) {
  var match = /^https:\/\/([^/?#]+)(\/[^?#]*)?/i.exec(url);
  if (!match) return false;
  var host = match[1].toLowerCase();
  var path = match[2] || "";
  if (/(?:^|\.)(?:notion-static\.com|notionusercontent\.com)$/.test(host)) return true;
  if (host === "file.notion.so" || host === "file.notion.com") return true;
  return /(?:^|\.)amazonaws\.com$/.test(host) &&
    (/^(?:prod-files-secure|secure\.notion-static\.com)\./.test(host) ||
      /^\/(?:prod-files-secure|secure\.notion-static\.com)(?:\/|$)/i.test(path));
}

function imageExtension(mime) {
  var extensions = {
    "image/jpeg": "jpg", "image/png": "png", "image/gif": "gif",
    "image/webp": "webp", "image/avif": "avif", "image/svg+xml": "svg",
    "image/bmp": "bmp", "image/tiff": "tiff", "image/heic": "heic",
    "image/heif": "heif", "image/x-icon": "ico", "image/vnd.microsoft.icon": "ico",
    "image/apng": "apng"
  };
  return extensions[mime];
}

function uploadImage(url, folder, index) {
  var raw = folder + "/image-" + index;
  var mime;
  try {
    mime = shell("/usr/bin/curl -q -fsSL --globoff --proto '=https' --proto-redir '=https' " +
      "--connect-timeout 12 --max-time 60 --output " + quote(raw) + " -w '%{content_type}' " + quote(url));
  } catch (_) {
    throw new Error("第 " + index + " 张 Notion 图片下载失败。");
  }
  var extension = imageExtension(mime.split(";")[0].trim().toLowerCase());
  if (!extension) {
    extension = imageExtension(shell("/usr/bin/file -b --mime-type " + quote(raw)).trim());
  }
  if (!extension) throw new Error("第 " + index + " 张图片的格式无法识别。");

  // Unique filenames avoid overwriting another article’s image on filename-based hosts.
  var imageFile = folder + "/" + shell("/usr/bin/uuidgen").trim().toLowerCase() + "." + extension;
  shell("/bin/mv " + quote(raw) + " " + quote(imageFile));
  var result;
  try {
    var body = JSON.stringify({list: [imageFile]});
    result = JSON.parse(shell("/usr/bin/curl -q -fsS --noproxy '*' --connect-timeout 4 --max-time 90 " +
      "-H 'Content-Type: application/json' --data-binary " + quote(body) + " http://127.0.0.1:36677/upload"));
  } catch (_) {
    throw new Error("第 " + index + " 张图未能交给 PicGo。请检查 PicGo 和本机 36677 端口。");
  }
  var uploaded = result && Array.isArray(result.result) && result.result[0];
  if (!result || result.success !== true || typeof uploaded !== "string" ||
      !/^https:\/\/[^\s<>]+$/i.test(uploaded) || isNotionFile(uploaded)) {
    throw new Error("PicGo 未返回第 " + index + " 张图的 HTTPS 直链，请检查默认图床。");
  }
  return uploaded.replace(/\(/g, "%28").replace(/\)/g, "%29");
}

function replaceImages(markdown, migrate) {
  var fenced = null;
  return (markdown.match(/[^\n]*\n|[^\n]+$/g) || []).map(function (line) {
    var fence = /^\s*(?:>\s*)?(`{3,}|~{3,})([^\r\n]*)\r?\n?$/.exec(line);
    if (fenced) {
      if (fence && fence[1][0] === fenced[0] && fence[1].length >= fenced.length &&
          !fence[2].trim()) fenced = null;
      return line;
    }
    if (fence) {
      fenced = fence[1];
      return line;
    }
    var imageLine = /^(\s*(?:(?:>\s*|[-+*]\s+|\d+[.)]\s+))*)(!\[(?:\\.|[^\]\\])*\]\()(<[^<>\r\n]+>|[^\s]+?)(\)(?:[ \t]*)\r?\n?)$/;
    var imageTag = /^(\s*)<image\b([^<>]*?)(?:\/>|>(.*?)<\/image>)([ \t]*\r?\n?)$/;
    var match = imageLine.exec(line);
    if (match) {
      var source = match[3].replace(/^<|>$/g, "");
      var replacement = migrate(source);
      return replacement === source ? line : match[1] + match[2] + replacement + match[4];
    }
    match = imageTag.exec(line);
    if (!match) return line;
    var src = /\bsource="([^"]+)"/.exec(match[2]);
    if (!src) return line;
    var caption = (match[3] || "").replace(/<\/?(?:b|i|s|u|span)\b[^>]*>/gi, "")
      .replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"')
      .replace(/&amp;/g, "&").replace(/[\\\[\]]/g, "\\$&");
    return match[1] + "![" + caption + "](<" + migrate(src[1]) + ">)" + match[4];
  }).join("");
}

function run(args) {
  var clipboard = clipboardArticle();
  var input = args.length ? args[0] : clipboard.input;
  var id;
  try {
    id = pageID(input);
  } catch (error) {
    id = clipboard.id;
    if (!id) {
      if (!clipboard.html) throw error;
      var answer = app.displayDialog(
        "已读取复制的 Notion 正文。请粘贴对应的 Notion 页面链接。",
        {withTitle: "导出 Notion 正文", defaultAnswer: "",
          buttons: ["取消", "继续"], defaultButton: "继续", cancelButton: "取消"}
      );
      id = pageID(answer.textReturned);
    }
  }
  var copyMatches = !clipboard.id || clipboard.id === id;
  var markdown = getPage(id, copiedLinkRuns(copyMatches ? clipboard.html : ""));
  var folder;
  var accepted = new Map();
  try {
    return replaceImages(markdown, function (original) {
      var url = sourceURL(original);
      if (/^notion-file(?:-block)?:/i.test(url)) {
        throw new Error("正文中有 Notion 未提供下载链接的图片。");
      }
      if (!isNotionFile(url)) return original;
      var fileKey = url.split(/[?#]/)[0];
      if (!accepted.has(fileKey)) {
        if (!folder) folder = shell("/usr/bin/mktemp -d /tmp/notion-bear.XXXXXXXX").trim();
        accepted.set(fileKey, uploadImage(url, folder, accepted.size + 1));
      }
      return accepted.get(fileKey);
    });
  } finally {
    if (folder) shell("/bin/rm -r " + quote(folder));
  }
}
JXA
