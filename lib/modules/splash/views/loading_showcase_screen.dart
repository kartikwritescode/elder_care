import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../app/widgets/eldercare_loaders.dart';
import 'splash_screen.dart';

enum _ShieldStyleFilter { all, minimal, stream, glow }

enum _PreviewSurface { mist, white, night }

class _ShieldVariationItem {
  final String number;
  final String name;
  final String widgetName;
  final String subtitle;
  final String tag;
  final String sampleMessage;
  final List<_ShieldStyleFilter> filters;
  final Widget Function(double size, bool dark) builder;

  const _ShieldVariationItem({
    required this.number,
    required this.name,
    required this.widgetName,
    required this.subtitle,
    required this.tag,
    required this.sampleMessage,
    required this.filters,
    required this.builder,
  });
}

/// Focused showcase displaying ONLY the 6 ElderCare "Shield of Care"
/// variations, led by the minimal continuous-stream design.
class LoadingShowcaseScreen extends StatefulWidget {
  final bool showBackButton;

  const LoadingShowcaseScreen({
    super.key,
    this.showBackButton = true,
  });

  @override
  State<LoadingShowcaseScreen> createState() => _LoadingShowcaseScreenState();
}

class _LoadingShowcaseScreenState extends State<LoadingShowcaseScreen> {
  _ShieldStyleFilter _filter = _ShieldStyleFilter.all;
  _PreviewSurface _surface = _PreviewSurface.mist;

  late final List<_ShieldVariationItem> _items = [
    _ShieldVariationItem(
      number: '01',
      name: 'Pure Stream',
      widgetName: 'ShieldStreamTraceLoader',
      subtitle: 'Zero background splash — one seamless flowing ribbon',
      tag: 'Minimal',
      sampleMessage: 'Connecting your care circle…',
      filters: const [_ShieldStyleFilter.minimal, _ShieldStyleFilter.stream],
      builder: (size, dark) =>
          ShieldStreamTraceLoader(size: size, darkSurface: dark),
    ),
    _ShieldVariationItem(
      number: '02',
      name: 'Dual Chase',
      widgetName: 'ShieldDualChaseLoader',
      subtitle: 'Sage & amber streams chasing endlessly with zero pause',
      tag: 'Continuous',
      sampleMessage: 'Syncing device status…',
      filters: const [_ShieldStyleFilter.minimal, _ShieldStyleFilter.stream],
      builder: (size, dark) =>
          ShieldDualChaseLoader(size: size, darkSurface: dark),
    ),
    _ShieldVariationItem(
      number: '03',
      name: 'Silk Ink',
      widgetName: 'ShieldSilkDrawLoader',
      subtitle: 'Single crisp stroke drawing on and gliding cleanly away',
      tag: 'Minimal',
      sampleMessage: 'Preparing your dashboard…',
      filters: const [_ShieldStyleFilter.minimal],
      builder: (size, dark) =>
          ShieldSilkDrawLoader(size: size, darkSurface: dark),
    ),
    _ShieldVariationItem(
      number: '04',
      name: 'Classic Glow',
      widgetName: 'HeartCheckTraceLoader',
      subtitle: 'Original trace with golden tip, center dot & soft bloom',
      tag: 'Glow',
      sampleMessage: 'Verifying your safe session…',
      filters: const [_ShieldStyleFilter.glow],
      builder: (size, dark) =>
          HeartCheckTraceLoader(size: size, darkSurface: dark),
    ),
    _ShieldVariationItem(
      number: '05',
      name: 'Echo Ribbon',
      widgetName: 'ShieldEchoRibbonLoader',
      subtitle: 'Double heart contours flowing in opposite directions',
      tag: 'Continuous',
      sampleMessage: 'Linking caregiver & family…',
      filters: const [_ShieldStyleFilter.minimal, _ShieldStyleFilter.stream],
      builder: (size, dark) =>
          ShieldEchoRibbonLoader(size: size, darkSurface: dark),
    ),
    _ShieldVariationItem(
      number: '06',
      name: 'Pulse Check',
      widgetName: 'ShieldPulseLineLoader',
      subtitle: 'Clean outline with a gentle shimmer & checkmark beat',
      tag: 'Subtle',
      sampleMessage: 'Everything looks good…',
      filters: const [_ShieldStyleFilter.minimal, _ShieldStyleFilter.glow],
      builder: (size, dark) =>
          ShieldPulseLineLoader(size: size, darkSurface: dark),
    ),
  ];

  bool get _isDark => _surface == _PreviewSurface.night;

  Color get _cardBg => switch (_surface) {
        _PreviewSurface.mist => ElderCareLoaderColors.mintLight,
        _PreviewSurface.white => Colors.white,
        _PreviewSurface.night => ElderCareLoaderColors.nightTeal,
      };

  Color get _cardBorder => _isDark
      ? const Color(0xFF28504B)
      : ElderCareLoaderColors.mintBorder.withValues(alpha: 0.78);

  List<_ShieldVariationItem> get _filteredItems {
    if (_filter == _ShieldStyleFilter.all) return _items;
    return _items.where((i) => i.filters.contains(_filter)).toList();
  }

  void _openFullScreenPreview(_ShieldVariationItem item) {
    Navigator.of(context).push(
      PageRouteBuilder<void>(
        transitionDuration: const Duration(milliseconds: 260),
        pageBuilder: (_, animation, __) {
          return FadeTransition(
            opacity: animation,
            child: _FullScreenShieldPreview(
              item: item,
              initialSurface: _surface,
            ),
          );
        },
      ),
    );
  }

  void _showComparisonSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (_) {
        return Container(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
          decoration: const BoxDecoration(
            color: ElderCareLoaderColors.cream,
            borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.black12,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Before vs After',
                  style: GoogleFonts.nunito(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: ElderCareLoaderColors.deepTeal,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Old splash dots vs minimal Pure Stream shield',
                  textAlign: TextAlign.center,
                  style: GoogleFonts.nunito(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54,
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: Container(
                        height: 170,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: Colors.grey.shade200),
                        ),
                        child: Column(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade100,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                'CURRENT',
                                style: GoogleFonts.nunito(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.7,
                                  color: Colors.black54,
                                ),
                              ),
                            ),
                            const Spacer(),
                            const LoadingDots(),
                            const Spacer(),
                            Text(
                              'Plain 3 dots',
                              style: GoogleFonts.nunito(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Colors.black45,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Container(
                        height: 170,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: ElderCareLoaderColors.mintLight,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: ElderCareLoaderColors.mintBorder,
                          ),
                        ),
                        child: Column(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 3),
                              decoration: BoxDecoration(
                                color: ElderCareLoaderColors.deepTeal,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                'NEW',
                                style: GoogleFonts.nunito(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: 0.7,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const Spacer(),
                            const ShieldStreamTraceLoader(size: 86),
                            const Spacer(),
                            Text(
                              'Pure Stream',
                              style: GoogleFonts.nunito(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: ElderCareLoaderColors.deepTeal,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final heroItem = _items.first; // Pure Stream
    final items = _filteredItems;
    final canPop = widget.showBackButton && Navigator.of(context).canPop();

    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [
              ElderCareLoaderColors.mintLight,
              ElderCareLoaderColors.cream,
            ],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: SafeArea(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Header
                      Row(
                        children: [
                          if (canPop) ...[
                            Material(
                              color: Colors.white.withValues(alpha: 0.9),
                              borderRadius: BorderRadius.circular(14),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () => Navigator.of(context).pop(),
                                child: Container(
                                  width: 42,
                                  height: 42,
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: ElderCareLoaderColors.mintBorder
                                          .withValues(alpha: 0.8),
                                    ),
                                  ),
                                  child: const Icon(
                                    Icons.arrow_back_ios_new_rounded,
                                    size: 18,
                                    color: ElderCareLoaderColors.deepTeal,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                          ],
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Shield of Care',
                                  style: GoogleFonts.nunito(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w800,
                                    color: ElderCareLoaderColors.deepTeal,
                                    height: 1.1,
                                  ),
                                ),
                                Text(
                                  '6 variations · tap any for full-screen',
                                  style: GoogleFonts.nunito(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: ElderCareLoaderColors.deepTeal
                                        .withValues(alpha: 0.68),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Material(
                            color: Colors.white.withValues(alpha: 0.92),
                            borderRadius: BorderRadius.circular(20),
                            child: InkWell(
                              borderRadius: BorderRadius.circular(20),
                              onTap: _showComparisonSheet,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: ElderCareLoaderColors.amber
                                        .withValues(alpha: 0.6),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(
                                      Icons.compare_arrows_rounded,
                                      size: 16,
                                      color: Color(0xFF9A6818),
                                    ),
                                    const SizedBox(width: 4),
                                    Text(
                                      'Compare',
                                      style: GoogleFonts.nunito(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w800,
                                        color: const Color(0xFF9A6818),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),

                      const SizedBox(height: 16),

                      // FEATURED HERO — Pure Stream (minimal continuous trace)
                      GestureDetector(
                        onTap: () => _openFullScreenPreview(heroItem),
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 260),
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
                          decoration: BoxDecoration(
                            color: _cardBg,
                            borderRadius: BorderRadius.circular(26),
                            border: Border.all(color: _cardBorder),
                            boxShadow: [
                              BoxShadow(
                                color: ElderCareLoaderColors.deepTeal
                                    .withValues(alpha: _isDark ? 0.25 : 0.08),
                                blurRadius: 20,
                                offset: const Offset(0, 8),
                              ),
                            ],
                          ),
                          child: Column(
                            children: [
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Flexible(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 10, vertical: 4),
                                      decoration: BoxDecoration(
                                        color: ElderCareLoaderColors.amber
                                            .withValues(
                                                alpha: _isDark ? 0.22 : 0.16),
                                        borderRadius: BorderRadius.circular(20),
                                      ),
                                      child: Text(
                                        '01 • PURE CONTINUOUS STREAM',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: GoogleFonts.nunito(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.6,
                                          color: _isDark
                                              ? ElderCareLoaderColors.amberLight
                                              : const Color(0xFF8C5B12),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Icon(
                                    Icons.open_in_full_rounded,
                                    size: 16,
                                    color: _isDark
                                        ? Colors.white54
                                        : ElderCareLoaderColors.deepTeal
                                            .withValues(alpha: 0.55),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 14),
                              ShieldStreamTraceLoader(
                                size: 122,
                                darkSurface: _isDark,
                              ),
                              const SizedBox(height: 10),
                              Text(
                                'No background splash · pure flowing trace',
                                style: GoogleFonts.nunito(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: _isDark
                                      ? const Color(0xFFA7C6BE)
                                      : ElderCareLoaderColors.deepTeal
                                          .withValues(alpha: 0.72),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      const SizedBox(height: 16),

                      // Surface Switcher
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 2),
                            child: Text(
                              'Surface:',
                              style: GoogleFonts.nunito(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                color: ElderCareLoaderColors.deepTeal
                                    .withValues(alpha: 0.78),
                              ),
                            ),
                          ),
                          _surfacePill('Mist', _PreviewSurface.mist,
                              ElderCareLoaderColors.mintLight),
                          _surfacePill(
                              'White', _PreviewSurface.white, Colors.white),
                          _surfacePill('Night', _PreviewSurface.night,
                              ElderCareLoaderColors.nightTeal),
                        ],
                      ),

                      const SizedBox(height: 12),

                      // Style Filter Pills
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: _ShieldStyleFilter.values.map((f) {
                            final selected = _filter == f;
                            return Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: GestureDetector(
                                onTap: () => setState(() => _filter = f),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 200),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 16, vertical: 8),
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? ElderCareLoaderColors.deepTeal
                                        : Colors.white.withValues(alpha: 0.9),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: selected
                                          ? ElderCareLoaderColors.deepTeal
                                          : ElderCareLoaderColors.mintBorder,
                                    ),
                                  ),
                                  child: Text(
                                    _filterLabel(f),
                                    style: GoogleFonts.nunito(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: selected
                                          ? Colors.white
                                          : ElderCareLoaderColors.deepTeal,
                                    ),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // 2-Column Grid of All 6 Shield Variations
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 2,
                    crossAxisSpacing: 12,
                    mainAxisSpacing: 12,
                    childAspectRatio: 0.80,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => _buildCard(items[index]),
                    childCount: items.length,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCard(_ShieldVariationItem item) {
    final titleColor =
        _isDark ? Colors.white : ElderCareLoaderColors.deepTeal;
    final subColor = _isDark
        ? const Color(0xFFA7C6BE)
        : Colors.black.withValues(alpha: 0.56);

    return GestureDetector(
      onTap: () => _openFullScreenPreview(item),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 240),
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 13),
        decoration: BoxDecoration(
          color: _cardBg,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: _cardBorder),
          boxShadow: [
            BoxShadow(
              color: ElderCareLoaderColors.deepTeal
                  .withValues(alpha: _isDark ? 0.24 : 0.06),
              blurRadius: 16,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  item.number,
                  style: GoogleFonts.nunito(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: _isDark
                        ? ElderCareLoaderColors.amberLight
                        : ElderCareLoaderColors.amber,
                  ),
                ),
                Flexible(
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: ElderCareLoaderColors.sage
                          .withValues(alpha: _isDark ? 0.22 : 0.16),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      item.tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.nunito(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w800,
                        color: _isDark
                            ? const Color(0xFFB5E3D6)
                            : ElderCareLoaderColors.deepTeal,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            Expanded(
              child: Center(
                child: item.builder(92, _isDark),
              ),
            ),
            Text(
              item.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.nunito(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: titleColor,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              item.subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: GoogleFonts.nunito(
                fontSize: 11,
                fontWeight: FontWeight.w600,
                color: subColor,
                height: 1.25,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _surfacePill(String label, _PreviewSurface target, Color swatch) {
    final selected = _surface == target;
    return GestureDetector(
      onTap: () => setState(() => _surface = target),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected
              ? ElderCareLoaderColors.deepTeal
              : Colors.white.withValues(alpha: 0.9),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? ElderCareLoaderColors.deepTeal
                : ElderCareLoaderColors.mintBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 11,
              height: 11,
              decoration: BoxDecoration(
                color: swatch,
                shape: BoxShape.circle,
                border: Border.all(
                  color: selected ? Colors.white70 : Colors.black26,
                  width: 1,
                ),
              ),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: GoogleFonts.nunito(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color:
                    selected ? Colors.white : ElderCareLoaderColors.deepTeal,
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _filterLabel(_ShieldStyleFilter f) => switch (f) {
        _ShieldStyleFilter.all => 'All (6)',
        _ShieldStyleFilter.minimal => 'No Splash',
        _ShieldStyleFilter.stream => 'Continuous',
        _ShieldStyleFilter.glow => 'With Glow',
      };
}

class _FullScreenShieldPreview extends StatefulWidget {
  final _ShieldVariationItem item;
  final _PreviewSurface initialSurface;

  const _FullScreenShieldPreview({
    required this.item,
    required this.initialSurface,
  });

  @override
  State<_FullScreenShieldPreview> createState() =>
      _FullScreenShieldPreviewState();
}

class _FullScreenShieldPreviewState extends State<_FullScreenShieldPreview> {
  late _PreviewSurface _surface = widget.initialSurface;
  double _size = 148;

  bool get _isDark => _surface == _PreviewSurface.night;

  @override
  Widget build(BuildContext context) {
    final fg = _isDark ? Colors.white : ElderCareLoaderColors.deepTeal;
    final subFg = _isDark
        ? const Color(0xFFA7C6BE)
        : ElderCareLoaderColors.deepTeal.withValues(alpha: 0.72);

    return Scaffold(
      body: AnimatedContainer(
        duration: const Duration(milliseconds: 260),
        decoration: BoxDecoration(
          gradient: _surface == _PreviewSurface.mist
              ? const LinearGradient(
                  colors: [
                    ElderCareLoaderColors.mintLight,
                    ElderCareLoaderColors.cream,
                  ],
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                )
              : null,
          color: _surface == _PreviewSurface.white
              ? Colors.white
              : (_surface == _PreviewSurface.night
                  ? ElderCareLoaderColors.nightTeal
                  : null),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(
                        color: ElderCareLoaderColors.amber
                            .withValues(alpha: _isDark ? 0.22 : 0.16),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        '${widget.item.number} · ${widget.item.tag.toUpperCase()}',
                        style: GoogleFonts.nunito(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                          color: _isDark
                              ? ElderCareLoaderColors.amberLight
                              : const Color(0xFF8C5B12),
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: () => Navigator.of(context).pop(),
                      style: IconButton.styleFrom(
                        backgroundColor: _isDark
                            ? Colors.white.withValues(alpha: 0.12)
                            : Colors.white.withValues(alpha: 0.9),
                      ),
                      icon: Icon(Icons.close_rounded, color: fg),
                    ),
                  ],
                ),
              ),

              const Spacer(),

              widget.item.builder(_size, _isDark),
              const SizedBox(height: 22),
              Text(
                widget.item.name,
                style: GoogleFonts.nunito(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: fg,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                widget.item.sampleMessage,
                style: GoogleFonts.nunito(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                  color: subFg,
                ),
              ),
              const SizedBox(height: 10),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : ElderCareLoaderColors.deepTeal.withValues(alpha: 0.07),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  widget.item.widgetName,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: subFg,
                  ),
                ),
              ),

              const Spacer(),

              Container(
                margin: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
                decoration: BoxDecoration(
                  color: _isDark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.white.withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(
                    color: _isDark
                        ? Colors.white12
                        : ElderCareLoaderColors.mintBorder,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _chip('Mist', _PreviewSurface.mist, fg),
                        _chip('White', _PreviewSurface.white, fg),
                        _chip('Night', _PreviewSurface.night, fg),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Text(
                          'Size',
                          style: GoogleFonts.nunito(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: subFg,
                          ),
                        ),
                        Expanded(
                          child: Slider(
                            value: _size,
                            min: 64,
                            max: 210,
                            activeColor: _isDark
                                ? ElderCareLoaderColors.amber
                                : ElderCareLoaderColors.deepTeal,
                            inactiveColor: _isDark
                                ? Colors.white24
                                : ElderCareLoaderColors.mintBorder,
                            onChanged: (v) => setState(() => _size = v),
                          ),
                        ),
                        Text(
                          '${_size.round()}',
                          style: GoogleFonts.nunito(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: fg,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chip(String label, _PreviewSurface value, Color fg) {
    final selected = _surface == value;
    return GestureDetector(
      onTap: () => setState(() => _surface = value),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: selected
              ? (_isDark
                  ? ElderCareLoaderColors.amber
                  : ElderCareLoaderColors.deepTeal)
              : (_isDark ? Colors.white10 : Colors.grey.shade100),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Text(
          label,
          style: GoogleFonts.nunito(
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
            color: selected
                ? (_isDark ? ElderCareLoaderColors.nightTeal : Colors.white)
                : fg,
          ),
        ),
      ),
    );
  }
}
