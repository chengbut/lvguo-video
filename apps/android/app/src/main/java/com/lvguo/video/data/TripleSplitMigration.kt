package com.lvguo.video.data

/*
 * 511 旧 triple 逻辑全删：一次性变换保历史在
 * AppState.retireTripleOnce（只跑一遍，下版整段删），
 * 服务端旧记录入账规范化在 LvguoSync.normalizeSyncKey。
 * 文件留空壳因快照推送不支持删除（同 LiquidGlass.kt）。
 */
