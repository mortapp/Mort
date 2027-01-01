import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/theme/mort_colors.dart';
import '../../core/theme/mort_spacing.dart';
import '../../core/theme/mort_tokens.dart';
import '../../core/widgets/mort_liquid_glass.dart';

/// Adult/business navigation keeps the same four destinations as the teen
/// shell, with one contextual Post action in the center.
class AdultShell extends StatefulWidget {
  const AdultShell({super.key, required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  State<AdultShell> createState() => _AdultShellState();
}

class _AdultShellState extends State<AdultShell> {
  final List<int> _destinationHistory = [];

  bool get _canReturnToPreviousDestination => _destinationHistory.isNotEmpty;

  void _selectDestination(int index) {
    final current = widget.navigationShell.currentIndex;
    if (index == 2) {
      context.push('/adult/post-job');
      return;
    }
    final branchIndex = index > 2 ? index - 1 : index;
    if (branchIndex == current) {
      widget.navigationShell.goBranch(branchIndex, initialLocation: true);
      return;
    }
    setState(() {
      _destinationHistory.remove(branchIndex);
      _destinationHistory.add(current);
    });
    widget.navigationShell.goBranch(branchIndex);
  }

  void _returnToPreviousDestination() {
    if (_destinationHistory.isEmpty) return;
    final index = _destinationHistory.removeLast();
    setState(() {});
    widget.navigationShell.goBranch(index);
  }

  @override
  Widget build(BuildContext context) {
    final keyboardVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    final palette = MortAdaptivePalette.of(context);
    return AdultNavigationScope(
      canGoBack: _canReturnToPreviousDestination,
      onBack: _returnToPreviousDestination,
      child: PopScope(
        canPop: !_canReturnToPreviousDestination,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _returnToPreviousDestination();
        },
        child: Scaffold(
          backgroundColor: palette.background,
          body: widget.navigationShell,
          bottomNavigationBar: keyboardVisible
              ? null
              : _AdultNavigationBar(
                  currentIndex: widget.navigationShell.currentIndex,
                  onDestinationSelected: _selectDestination,
                ),
        ),
      ),
    );
  }
}

class AdultNavigationScope extends InheritedWidget {
  const AdultNavigationScope({
    super.key,
    required this.canGoBack,
    required this.onBack,
    required super.child,
  });

  final bool canGoBack;
  final VoidCallback onBack;

  static AdultNavigationScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AdultNavigationScope>();

  @override
  bool updateShouldNotify(AdultNavigationScope oldWidget) =>
      canGoBack != oldWidget.canGoBack || onBack != oldWidget.onBack;
}

class _AdultNavigationBar extends StatelessWidget {
  const _AdultNavigationBar({
    required this.currentIndex,
    required this.onDestinationSelected,
  });

  final int currentIndex;
  final ValueChanged<int> onDestinationSelected;

  static const _destinations = <_AdultDestination>[
    _AdultDestination('Home', Icons.home_outlined, Icons.home_rounded),
    _AdultDestination('Explore', Icons.search_outlined, Icons.search_rounded),
    _AdultDestination('Post', Icons.add_rounded, Icons.add_rounded),
    _AdultDestination('Inbox', Icons.inbox_outlined, Icons.inbox_rounded),
    _AdultDestination(
      'Profile',
      Icons.person_outline_rounded,
      Icons.person_rounded,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final palette = MortAdaptivePalette.of(context);
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return SafeArea(
      top: false,
      minimum: const EdgeInsets.fromLTRB(
        MortSpacing.md,
        MortSpacing.xs,
        MortSpacing.md,
        MortSpacing.xs,
      ),
      child: LiquidGlassContainer(
        liveBlur: true,
        allowAndroidBlur: true,
        borderRadius: BorderRadius.circular(MortRadii.sheet),
        padding: const EdgeInsets.all(MortSpacing.xxs),
        child: Row(
          children: [
            for (var index = 0; index < _destinations.length; index++)
              Expanded(
                child: _destination(
                  context,
                  index,
                  palette,
                  reduceMotion,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _destination(
    BuildContext context,
    int index,
    MortAdaptivePalette palette,
    bool reduceMotion,
  ) {
    final item = _destinations[index];
    final isPost = index == 2;
    final selected = !isPost && currentIndex == (index > 2 ? index - 1 : index);
    return Semantics(
      button: true,
      selected: selected,
      label: isPost ? 'Post a job' : item.label,
      child: Tooltip(
        message: isPost ? 'Post a job' : item.label,
        child: InkWell(
          borderRadius: BorderRadius.circular(MortRadii.card),
          onTap: () => onDestinationSelected(index),
          child: AnimatedContainer(
            duration: reduceMotion ? Duration.zero : MortMotion.standard,
            curve: Curves.easeOutCubic,
            constraints: const BoxConstraints(
              minHeight: MortSpacing.minTouchTarget,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: MortSpacing.xxs,
              vertical: MortSpacing.xs,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isPost)
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: palette.primary,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.add_rounded,
                      color: palette.onPrimary,
                      size: 25,
                    ),
                  )
                else
                  Icon(
                    selected ? item.selectedIcon : item.icon,
                    size: 22,
                    color: selected ? palette.primary : palette.icon,
                  ),
                const SizedBox(height: MortSpacing.xxs),
                Text(
                  item.label,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: isPost
                        ? palette.text
                        : selected
                        ? palette.text
                        : palette.textMuted,
                    fontWeight: selected || isPost
                        ? FontWeight.w700
                        : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AdultDestination {
  const _AdultDestination(this.label, this.icon, this.selectedIcon);

  final String label;
  final IconData icon;
  final IconData selectedIcon;
}
