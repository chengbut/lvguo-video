/* Copyright (c) 2026 Qyin24 | SPDX-License-Identifier: MIT
 *
 * 迁移说明（493）：本文件原为借 Qyin24/qyin-liquid-glass v3.0.1
 * 参数自研的液态玻璃实现（反光三档、Governor、玻璃开关/滑杆、
 * 按压弹簧，535 行）。老板已批准把上游源码原样复制进工程，
 * 现全部改用上游组件，本文件只留空壳注释、无任何符号定义
 * （推送走 GitHub snapshot 不支持删文件，覆盖后无重复定义）：
 * - 上游源码：com/qyin/liquidglass/（core *.java）与
 *   com/qyin/liquidglass/compose/（*.kt），LICENSE-MIT 同目录，
 *   文件头版权声明保留、内容未改一字；
 * - 底栏胶囊：GlassTabsWithIcons（搜索为 actions 独立槽）；
 * - 弹窗：GlassSurface（Glass.kt 的 GlassAlertDialog 手机分支）；
 * - 播放器控件按钮/进度滑杆/开关、设置等处玻璃开关滑杆：
 *   GlassButton / GlassSlider（deferred+onPreview 气泡）/
 *   GlassSwitch，样式统一经 Glass.kt 的 lvGlassStyle 工厂；
 * - 视频画面无可靠背景取样处不传 backdrop，走上游分层光影
 *   降级；TV 全程走原静态路径，观感与焦点不变。
 * 残留：glassSurface 修饰符面（分类胶囊/卡片/面板底等非按钮
 * 表面）与 GlassChip 仍为宿主静态光影，未被上游组件替代。
 */
package com.lvguo.video.ui
