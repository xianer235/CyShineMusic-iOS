import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../shell_route_utils.dart';

// Shared toolbar metrics: consumed both by the AppShell scroll state machine
// (app_shell.dart) and by the bottom toolbar widgets (widgets/).

const double toolbarMaxActionWidth = 76;
const double toolbarMinActionWidth = 48;
const double toolbarMinActionHeight = 50;
const double toolbarWideLayoutBreakpoint = 600;
const double toolbarWideMaxActionWidth = 96;
const double toolbarWideMinActionHeight = 60;
const double toolbarHorizontalPadding = 12;
const double toolbarActionVerticalChrome = 39;
const double toolbarWideActionVerticalChrome = 48;
const double toolbarLabelFontSize = 10.5;
const double toolbarWideLabelFontSize = 12;
const double toolbarIconSize = 22;
const double toolbarWideIconSize = 25;
const double toolbarIconExtent = 24;
const double toolbarWideIconExtent = 28;
const int toolbarActionCount = 4;
const double toolbarProgressStrokeWidth = 2.4;
const double toolbarMinimumBottomInset = 10;
const double toolbarDefaultTravelExtent = 68;
const double toolbarScrollDeltaEpsilon = 0.1;
const double toolbarHideDirectionThreshold = 0.72;
const double toolbarShowDirectionThreshold = 0.28;
const double toolbarHitTestRevealThreshold = 0.02;
const double toolbarFadeRevealExtent = 0.34;
bool toolbarUsesWideMetrics(Size viewport) =>
    viewport.shortestSide >= toolbarWideLayoutBreakpoint;

double toolbarMaxActionWidthFor(Size viewport) =>
    toolbarUsesWideMetrics(viewport)
    ? toolbarWideMaxActionWidth
    : toolbarMaxActionWidth;

double toolbarMinActionHeightFor(Size viewport) =>
    toolbarUsesWideMetrics(viewport)
    ? toolbarWideMinActionHeight
    : toolbarMinActionHeight;

double toolbarActionVerticalChromeFor(Size viewport) =>
    toolbarUsesWideMetrics(viewport)
    ? toolbarWideActionVerticalChrome
    : toolbarActionVerticalChrome;

double toolbarLabelFontSizeFor(Size viewport) =>
    toolbarUsesWideMetrics(viewport)
    ? toolbarWideLabelFontSize
    : toolbarLabelFontSize;

double toolbarIconSizeFor(Size viewport) =>
    toolbarUsesWideMetrics(viewport) ? toolbarWideIconSize : toolbarIconSize;

double toolbarIconExtentFor(Size viewport) => toolbarUsesWideMetrics(viewport)
    ? toolbarWideIconExtent
    : toolbarIconExtent;

double toolbarHeightFor(BuildContext context) {
  final viewport = MediaQuery.sizeOf(context);
  final labelHeight = MediaQuery.textScalerOf(
    context,
  ).scale(toolbarLabelFontSizeFor(viewport));
  return math.max(
        toolbarMinActionHeightFor(viewport),
        toolbarActionVerticalChromeFor(viewport) + labelHeight,
      ) +
      8;
}

double toolbarOpacityFor(double reveal) {
  final fadeProgress = (reveal / toolbarFadeRevealExtent)
      .clamp(0.0, 1.0)
      .toDouble();
  return Curves.easeOut.transform(fadeProgress);
}

/// 逻辑 tab 序号。**播放页不是 tab**（它是浮层，只借用 2 号位），所以
/// branch 序号要减掉它：见 [branchIndexFor]。
int toolbarIndexFor(String location) => switch (shellSectionFor(location)) {
  ShellSection.discovery => 0,
  ShellSection.library => 1,
  ShellSection.playlists => 2,
  ShellSection.player => 3,
  ShellSection.settings => 4,
};

/// 逻辑序号 → `StatefulShellRoute` 的分支序号（播放页不占分支）。
int branchIndexFor(int toolbarIndex) =>
    toolbarIndex <= 2 ? toolbarIndex : toolbarIndex - 1;
