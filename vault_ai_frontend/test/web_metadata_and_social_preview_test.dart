import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

File _webFile(String relative) {
  return File('web/$relative');
}

void main() {
  group('web/index.html metadata', () {
    const title = 'SVaultAI — Encrypted Digital Vault';
    const description =
        'An encrypted digital vault for files, photos, logins, memories, digital assets and crypto. AI chat and optional beneficiary access. Free base vault.';
    late String html;

    setUpAll(() async {
      final f = _webFile('index.html');
      expect(await f.exists(), isTrue,
          reason: 'vault_ai_frontend/web/index.html must exist');
      html = await f.readAsString();
    });

    test('title is SVaultAI', () {
      expect(html, contains('<title>$title</title>'));
    });

    test('meta description is the SVaultAI copy', () {
      expect(
        html,
        contains(
          'name="description" content="$description"',
        ),
      );
    });

    test('canonical URL points at svaultai.com', () {
      expect(
        html,
        contains('<link rel="canonical" href="https://app.svaultai.com/">'),
      );
    });

    test('theme-color is the SVaultAI brand canvas #0F1115', () {
      expect(
        html,
        contains('<meta name="theme-color" content="#0F1115">'),
      );
    });

    group('Open Graph tags', () {
      test('og:title = SVaultAI', () {
        expect(html, contains('property="og:title" content="$title"'));
      });

      test('og:description = tagline', () {
        expect(
          html,
          contains(
            'property="og:description" '
            'content="$description"',
          ),
        );
      });

      test('og:type = website', () {
        expect(html, contains('property="og:type" content="website"'));
      });

      test('og:url = https://app.svaultai.com/', () {
        expect(
          html,
          contains('property="og:url" content="https://app.svaultai.com/"'),
        );
      });

      test('og:image = https://app.svaultai.com/og-image.png', () {
        expect(
          html,
          contains(
            'property="og:image" '
            'content="https://app.svaultai.com/og-image.png"',
          ),
        );
      });

      test('og:image has width + height (1200x630)', () {
        expect(html, contains('property="og:image:width" content="1200"'));
        expect(html, contains('property="og:image:height" content="630"'));
      });

      test('og:site_name = SVaultAI', () {
        expect(html, contains('property="og:site_name" content="SVaultAI"'));
      });
    });

    group('Twitter tags', () {
      test('twitter:card = summary_large_image', () {
        expect(
          html,
          contains('name="twitter:card" content="summary_large_image"'),
        );
      });

      test('twitter:title = SVaultAI', () {
        expect(html, contains('name="twitter:title" content="$title"'));
      });

      test('twitter:description = tagline', () {
        expect(
          html,
          contains(
            'name="twitter:description" '
            'content="$description"',
          ),
        );
      });

      test('twitter:image = https://app.svaultai.com/og-image.png', () {
        expect(
          html,
          contains(
            'name="twitter:image" '
            'content="https://app.svaultai.com/og-image.png"',
          ),
        );
      });
    });

    group('Apple / PWA tags', () {
      test('apple-mobile-web-app-title = SVaultAI', () {
        expect(
          html,
          contains(
            'name="apple-mobile-web-app-title" content="SVaultAI"',
          ),
        );
      });

      test('application-name = SVaultAI', () {
        expect(
          html,
          contains('name="application-name" content="SVaultAI"'),
        );
      });

      test('apple-touch-icon points at the 180px Apple icon', () {
        expect(
          html,
          contains(
            'rel="apple-touch-icon" sizes="180x180" href="apple-touch-icon.png"',
          ),
        );
      });

      test('favicon-32x32.png is referenced (SVaultAI-branded)', () {
        expect(
            html,
            contains(
                'rel="icon" type="image/png" sizes="32x32" href="favicon-32x32.png"'));
      });

      test('manifest.json is linked', () {
        expect(html, contains('rel="manifest" href="manifest.json"'));
      });
    });

    test('no vault_ai_frontend or default Flutter branding in public HTML', () {
      expect(
        html.toLowerCase(),
        isNot(contains('vault_ai_frontend')),
        reason: 'The default Flutter project name must not be shipped',
      );
      expect(
        html.toLowerCase(),
        isNot(contains('a new flutter project')),
        reason: 'The default Flutter description must not be shipped',
      );
    });
  });

  group('web/manifest.json branding', () {
    late Map<String, dynamic> manifest;

    setUpAll(() async {
      final f = _webFile('manifest.json');
      expect(await f.exists(), isTrue,
          reason: 'vault_ai_frontend/web/manifest.json must exist');
      manifest = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
    });

    test('name = SVaultAI', () {
      expect(manifest['name'], 'SVaultAI');
    });

    test('short_name = SVaultAI', () {
      expect(manifest['short_name'], 'SVaultAI');
    });

    test('description is the SVaultAI copy', () {
      expect(manifest['description'],
          'SVaultAI: your private Digital Vault, supported non-custodial Assets and optional Concierge password checks.');
    });

    test('start_url = /', () {
      expect(manifest['start_url'], '/');
    });

    test('display = standalone', () {
      expect(manifest['display'], 'standalone');
    });

    test('theme_color matches the brand canvas #0F1115', () {
      expect(manifest['theme_color'], '#0F1115');
    });

    test('background_color matches the brand canvas #0F1115', () {
      expect(manifest['background_color'], '#0F1115');
    });

    test('no vault_ai_frontend or default Flutter branding in manifest', () {
      final asJson = jsonEncode(manifest).toLowerCase();
      expect(asJson, isNot(contains('vault_ai_frontend')));
      expect(asJson, isNot(contains('a new flutter project')));
    });

    test('icons list includes both 192 and 512 and their maskable variants',
        () {
      final icons = manifest['icons'] as List;
      final sources = icons.map((e) => (e as Map)['src']).toSet();
      expect(sources, contains('icons/Icon-192.png'));
      expect(sources, contains('icons/Icon-512.png'));
      expect(sources, contains('icons/Icon-maskable-192.png'));
      expect(sources, contains('icons/Icon-maskable-512.png'));
    });
  });

  group('web asset files exist with the correct dimensions', () {
    test('web/favicon.png exists and is non-empty', () async {
      final f = _webFile('favicon.png');
      expect(await f.exists(), isTrue);
      final bytes = await f.readAsBytes();
      expect(bytes.isNotEmpty, isTrue);

      expect(bytes.length, greaterThan(120));
    });

    test('web/og-image.png exists and is 1200x630', () async {
      final f = _webFile('og-image.png');
      expect(await f.exists(), isTrue,
          reason:
              'og-image.png must exist so link unfurls show the SVaultAI card '
              'on iMessage, WhatsApp, Slack, Discord, Facebook, LinkedIn, X.');
      final bytes = await f.readAsBytes();
      expect(bytes.length, greaterThan(2000),
          reason: 'og-image.png must be a real branded image, not a stub');

      final w = bytes[16] << 24 | bytes[17] << 16 | bytes[18] << 8 | bytes[19];
      final h = bytes[20] << 24 | bytes[21] << 16 | bytes[22] << 8 | bytes[23];
      expect(w, 1200, reason: 'og-image.png must be 1200 wide');
      expect(h, 630, reason: 'og-image.png must be 630 tall');
    });

    test('all PWA icons exist and are non-empty', () async {
      for (final name in [
        'icons/Icon-192.png',
        'icons/Icon-512.png',
        'icons/Icon-maskable-192.png',
        'icons/Icon-maskable-512.png',
      ]) {
        final f = _webFile(name);
        expect(await f.exists(), isTrue, reason: '$name must exist');
        final bytes = await f.readAsBytes();
        expect(bytes.length, greaterThan(500),
            reason: '$name must not be a stub');
      }
    });

    test('favicon and PWA icons are branded (heuristic size check)', () async {
      final favicon = await _webFile('favicon.png').readAsBytes();
      expect(favicon.length, greaterThan(200));

      final icon512 = await _webFile('icons/Icon-512.png').readAsBytes();
      expect(icon512.length, greaterThan(2000),
          reason: 'Icon-512.png should be a proper SVaultAI mark, not a stub');
    });
  });
}
