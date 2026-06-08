import 'package:html/parser.dart' as html_parser;
import 'package:html/dom.dart' as dom;

class ReadabilityParser {
  /// Extracts the main article container HTML from a raw HTML document string,
  /// preserving rich structural formatting while discarding sidebars, footers, ads, and navigation.
  static String extractCleanArticle(String html, String pageUrl) {
    try {
      final doc = html_parser.parse(html);

      // 1. Remove script, style, noscript, link elements from the document first
      final preRemoveSelectors = ['script', 'style', 'noscript', 'link', 'iframe', 'form', 'svg', 'canvas', 'button', 'input', 'select'];
      for (var selector in preRemoveSelectors) {
        doc.querySelectorAll(selector).forEach((el) => el.remove());
      }

      // 2. Score candidate container elements (div, article, section)
      final candidates = <dom.Element, double>{};
      final paragraphs = doc.querySelectorAll('p');

      for (var p in paragraphs) {
        final parent = p.parent;
        if (parent == null) continue;

        final text = p.text.trim();
        if (text.length < 20) continue; // Skip short paragraphs

        candidates.putIfAbsent(parent, () => 0.0);
        
        // Word count score + punctuation score
        double pScore = 1.0 + text.split(RegExp(r'\s+')).length;
        // Punctuation characters count (commas, periods, etc.)
        final punctCount = RegExp(r'[,，.。.!！？?;；\-—]').allMatches(text).length;
        pScore += punctCount;

        candidates[parent] = candidates[parent]! + pScore;

        final grandParent = parent.parent;
        if (grandParent != null) {
          candidates.putIfAbsent(grandParent, () => 0.0);
          candidates[grandParent] = candidates[grandParent]! + (pScore * 0.5);
        }
      }

      // Apply class/id keyword heuristics to refine scores
      final refinedCandidates = <dom.Element, double>{};
      candidates.forEach((element, score) {
        double elementScore = score;
        final id = (element.id).toLowerCase();
        final className = (element.className).toLowerCase();

        // Positive keywords
        final posKeywords = ['content', 'article', 'body', 'post', 'entry', 'main', 'story', 'text'];
        for (var kw in posKeywords) {
          if (id.contains(kw)) elementScore += 25;
          if (className.contains(kw)) elementScore += 25;
        }

        // Negative keywords
        final negKeywords = ['sidebar', 'footer', 'comment', 'nav', 'menu', 'ad', 'share', 'widget', 'promo', 'header', 'meta', 'social', 'masthead', 'aside'];
        for (var kw in negKeywords) {
          if (id.contains(kw)) elementScore -= 30;
          if (className.contains(kw)) elementScore -= 30;
        }

        // Apply link density penalty
        final linkDensity = _calculateLinkDensity(element);
        elementScore = elementScore * (1.0 - linkDensity);

        refinedCandidates[element] = elementScore;
      });

      dom.Element? bestCandidate;
      double highestScore = -999999.0;

      refinedCandidates.forEach((element, score) {
        if (score > highestScore) {
          highestScore = score;
          bestCandidate = element;
        }
      });

      // Fallback: if no good candidate found, search for the biggest containing element or body
      final mainContent = bestCandidate ?? doc.body ?? doc.documentElement;
      if (mainContent == null) return '';

      // Clean the selected container element.
      _cleanElement(mainContent, pageUrl);

      // Return clean innerHTML or clean text
      var cleanHtml = mainContent.innerHtml.trim();
      
      // Perform fallback clean paragraphs if inner HTML is empty/whitespace
      if (cleanHtml.isEmpty || RegExp(r'^\s*$').hasMatch(cleanHtml)) {
        return _cleanParagraphsOnly(doc);
      }

      return cleanHtml;
    } catch (_) {
      return '';
    }
  }

  static double _calculateLinkDensity(dom.Element element) {
    final textLength = element.text.trim().length;
    if (textLength == 0) return 0.0;

    int linkTextLength = 0;
    for (var link in element.querySelectorAll('a')) {
      linkTextLength += link.text.trim().length;
    }
    return linkTextLength / textLength;
  }

  static void _cleanElement(dom.Element container, String pageUrl) {
    // Replace WordPress block spacers with hr
    container.querySelectorAll('div.wp-block-spacer').forEach((el) {
      final hr = dom.Element.tag('hr');
      el.replaceWith(hr);
    });

    // 1. Remove noise selectors matching WebToEpub logic
    final noiseSelectors = [
      'nav', 'header', 'footer', 'aside', 'form', 'iframe', 'noscript',
      '[role="navigation"]', '[role="complementary"]',
      '.advert', '.ads', '.ad', '.adsbygoogle', '[id*="ad-"]', '[class*="ad-"]',
      '.share', '.sharing', '.social', '.related', '.related-articles', '.promo',
      '.cookie', '.cookies', '.newsletter', '.subscribe', '.subscribe-box',
      '.breadcrumb', '.breadcrumbs', '.comments', '#comments', '.comment'
    ];
    for (var selector in noiseSelectors) {
      container.querySelectorAll(selector).forEach((el) => el.remove());
    }

    // 2. Remove elements with high link density (WebToEpub heuristic)
    final elementsToDensityCheck = container.querySelectorAll('p, div, section, article, aside');
    final toRemove = <dom.Element>[];
    for (var el in elementsToDensityCheck) {
      final links = el.querySelectorAll('a').length;
      final textLen = el.text.trim().length;
      if (textLen > 0) {
        final density = links / (textLen / 100);
        if (density > 1.2) {
          toRemove.add(el);
        }
      }
    }
    for (var el in toRemove) {
      el.remove();
    }

    // 3. Remove tiny blocks (under 30 characters) that don't contain images/videos
    final tinyBlocks = container.querySelectorAll('div, p, section');
    for (var el in tinyBlocks) {
      final text = el.text.trim();
      if (text.length < 30) {
        final hasImg = el.querySelector('img') != null;
        final hasVideo = el.querySelector('video') != null;
        if (!hasImg && !hasVideo) {
          el.remove();
        }
      }
    }

    // 4. Resolve absolute image URLs and clean image elements
    container.querySelectorAll('img').forEach((img) {
      var src = img.attributes['src'] ??
          img.attributes['data-src'] ??
          img.attributes['data-lazy'] ??
          img.attributes['data-original'] ??
          '';
      if (src.isNotEmpty) {
        src = _resolveAbsoluteUrl(src, pageUrl);
        img.attributes['src'] = src;
        // Clean extra properties to keep styling uniform
        img.attributes.remove('width');
        img.attributes.remove('height');
        img.attributes.remove('srcset');
        img.attributes.remove('sizes');
        img.attributes['style'] = 'max-width:100%; border-radius:8px; margin: 12px 0; display:block;';
      }
    });

    // 5. Clean elements attributes: remove events and tracking attributes
    container.querySelectorAll('*').forEach((el) {
      final keysToRemove = <String>[];
      el.attributes.forEach((name, value) {
        final nameStr = name.toString().toLowerCase();
        if (nameStr.startsWith('on') || nameStr.contains('analytics') || nameStr.contains('tracking')) {
          keysToRemove.add(name.toString());
        }
      });
      for (var key in keysToRemove) {
        el.attributes.remove(key);
      }
    });

    // 6. Clean empty paragraphs and div elements
    container.querySelectorAll('p, div, span').forEach((el) {
      if (el.text.trim().isEmpty && el.querySelectorAll('img, video, iframe, hr').isEmpty) {
        el.remove();
      }
    });
  }

  static String _cleanParagraphsOnly(dom.Document doc) {
    final paras = doc.querySelectorAll('p')
        .map((p) => p.text.trim())
        .where((t) => t.length > 30)
        .toList();
    if (paras.isEmpty) return doc.body?.text.trim() ?? '';
    return paras.map((p) => '<p>$p</p>').join('\n\n');
  }

  static String _resolveAbsoluteUrl(String path, String baseUrl) {
    try {
      final base = Uri.parse(baseUrl);
      return base.resolve(path).toString();
    } catch (_) {
      return path;
    }
  }
}
