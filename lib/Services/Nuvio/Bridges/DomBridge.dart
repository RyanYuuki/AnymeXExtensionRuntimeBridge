import 'dart:convert';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

class DomBridge {
  int _docCounter = 0;
  int _elemCounter = 0;

  final Map<String, dom.Document> _documents = {};
  final Map<String, String> _baseUrls = {};
  final Map<String, Map<String, dom.Element>> _elements = {};

  String load(String html, {String baseUrl = ''}) {
    final docId = 'doc_${++_docCounter}';
    final document = html_parser.parse(html);
    _documents[docId] = document;
    _baseUrls[docId] = baseUrl;
    _elements[docId] = {};
    return docId;
  }

  List<dom.Element> _queryElements(dynamic root, String selector) {
    final containsRegex =
        RegExp(r':contains\(["' "'" r']?([^"' "'" r'\)]*)["' "'" r']?\)');
    final match = containsRegex.firstMatch(selector);
    if (match != null) {
      final textToFind = match.group(1) ?? '';
      final baseSelector = selector.replaceAll(containsRegex, '').trim();
      final effectiveSelector = baseSelector.isEmpty ? '*' : baseSelector;
      List<dom.Element> elements;
      if (root is dom.Document) {
        elements = root.querySelectorAll(effectiveSelector);
      } else if (root is dom.Element) {
        elements = root.querySelectorAll(effectiveSelector);
      } else {
        elements = [];
      }
      return elements.where((el) => el.text.contains(textToFind)).toList();
    }
    if (root is dom.Document) {
      return root.querySelectorAll(selector);
    } else if (root is dom.Element) {
      return root.querySelectorAll(selector);
    }
    return [];
  }

  String _storeElement(String docId, dom.Element el) {
    final elemMap = _elements[docId] ??= {};
    final elId = 'elem_${++_elemCounter}';
    elemMap[elId] = el;
    return elId;
  }

  String select(String docId, String selector) {
    final doc = _documents[docId];
    if (doc == null) return '[]';

    final matched = <String>[];
    try {
      final elements = _queryElements(doc, selector);
      for (final el in elements) {
        matched.add(_storeElement(docId, el));
      }
    } catch (_) {}

    return jsonEncode(matched);
  }

  String find(String docId, String parentId, String selector) {
    final elemMap = _elements[docId];
    if (elemMap == null) return '[]';

    final parent = elemMap[parentId];
    if (parent == null) return '[]';

    final matched = <String>[];
    try {
      final elements = _queryElements(parent, selector);
      for (final el in elements) {
        matched.add(_storeElement(docId, el));
      }
    } catch (_) {}

    return jsonEncode(matched);
  }

  String text(String docId, String elementIdsCsv) {
    final elemMap = _elements[docId];
    if (elemMap == null) return '';

    final ids = elementIdsCsv
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty);
    final buffer = StringBuffer();

    for (final id in ids) {
      final el = elemMap[id];
      if (el != null) {
        buffer.write(el.text);
      }
    }

    return buffer.toString();
  }

  String innerHtml(String docId, String elementId) {
    final elemMap = _elements[docId];
    if (elemMap == null) return '';
    final el = elemMap[elementId];
    return el?.innerHtml ?? '';
  }

  String html(String docId, String elementId) {
    if (elementId.isEmpty) {
      return _documents[docId]?.outerHtml ?? '';
    }
    final elemMap = _elements[docId];
    return elemMap?[elementId]?.outerHtml ?? '';
  }

  String attr(String docId, String elementId, String name) {
    final elemMap = _elements[docId];
    if (elemMap == null) return '__UNDEFINED__';

    final el = elemMap[elementId];
    if (el == null) return '__UNDEFINED__';

    if (el.attributes.containsKey(name)) {
      return el.attributes[name] ?? '';
    }
    return '__UNDEFINED__';
  }

  String next(String docId, String elementId) {
    final elemMap = _elements[docId];
    if (elemMap == null) return '__NONE__';

    final el = elemMap[elementId];
    if (el == null) return '__NONE__';

    final nextSibling = el.nextElementSibling;
    if (nextSibling == null) return '__NONE__';

    return _storeElement(docId, nextSibling);
  }

  String prev(String docId, String elementId) {
    final elemMap = _elements[docId];
    if (elemMap == null) return '__NONE__';

    final el = elemMap[elementId];
    if (el == null) return '__NONE__';

    final prevSibling = el.previousElementSibling;
    if (prevSibling == null) return '__NONE__';

    return _storeElement(docId, prevSibling);
  }

  String jsoupOp(String docId, String nodeId, String op, [String arg = '']) {
    final doc = _documents[docId];
    if (doc == null) return '!Document not found';
    final elemMap = _elements[docId] ??= {};
    final dom.Element? el = nodeId.isEmpty ? null : elemMap[nodeId];
    final dynamic target = nodeId.isEmpty ? doc : el;
    if (target == null) return '';

    try {
      switch (op) {
        case 'select':
          final els = _queryElements(target, arg);
          return jsonEncode(els.map((e) => _storeElement(docId, e)).toList());
        case 'selectFirst':
          final els = _queryElements(target, arg);
          return els.isEmpty ? '' : _storeElement(docId, els.first);
        case 'text':
          if (el != null) return el.text.trim();
          return doc.body?.text.trim() ?? '';
        case 'ownText':
          if (el == null) return '';
          final buf = StringBuffer();
          for (final n in el.nodes) {
            if (n is dom.Text) buf.write(n.text);
          }
          return buf.toString().trim();
        case 'wholeText':
          if (el != null) return el.text;
          return doc.body?.text ?? '';
        case 'html':
          if (el != null) return el.innerHtml;
          return doc.outerHtml;
        case 'outerHtml':
          if (el != null) return el.outerHtml;
          return doc.outerHtml;
        case 'attr':
          if (el == null) return '';
          return el.attributes[arg] ?? '';
        case 'hasAttr':
          if (el == null) return '0';
          return el.attributes.containsKey(arg) ? '1' : '0';
        case 'absUrl':
          if (el == null) return '';
          final raw = el.attributes[arg] ?? '';
          if (raw.isEmpty) return '';
          final base = _baseUrls[docId] ?? '';
          if (base.isEmpty) return raw;
          final baseUri = Uri.tryParse(base);
          if (baseUri == null) return raw;
          return baseUri.resolve(raw).toString();
        case 'tagName':
          return el?.localName ?? '#root';
        case 'id':
          return el?.id ?? '';
        case 'hasClass':
          return (el != null && el.classes.contains(arg)) ? '1' : '0';
        case 'data':
          return el?.text ?? '';
        case 'val':
          return el?.attributes['value'] ?? el?.text ?? '';
        case 'parent':
          final p = el?.parent;
          return p != null ? _storeElement(docId, p) : '';
        case 'children':
          final list = el != null ? el.children : (doc.documentElement?.children ?? const <dom.Element>[]);
          return jsonEncode(list.map((e) => _storeElement(docId, e)).toList());
        case 'nextElementSibling':
          final n = el?.nextElementSibling;
          return n != null ? _storeElement(docId, n) : '';
        case 'previousElementSibling':
          final p = el?.previousElementSibling;
          return p != null ? _storeElement(docId, p) : '';
        case 'location':
          return _baseUrls[docId] ?? '';
        default:
          return '!Unsupported DOM op: $op';
      }
    } catch (e) {
      return '!$e';
    }
  }

  void clear() {
    _documents.clear();
    _baseUrls.clear();
    _elements.clear();
  }
}
