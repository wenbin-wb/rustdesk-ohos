/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { wantAgent, WantAgent, common } from '@kit.AbilityKit';
import { AppLog } from '../common/AppLog';
import { messageOf } from '../common/errors';

/**
 * Keep a live session alive while the app is in the background.
 *
 * Without a continuous task the system freezes the process shortly after the app leaves the
 * foreground: the decoder stops receiving, the socket goes quiet, and the session is effectively
 * over the moment the user checks a message -- which for a remote-desktop client is the difference
 * between a usable tool and a demo. A continuous task with the DATA_TRANSFER mode is what the
 * platform offers for exactly this: work the user started and expects to continue.
 *
 * The task is started when the picture is up, not when the app launches: a client sitting on the
 * home page needs nothing in the background, and a task that is always running is both a battery
 * cost and something a reviewer will ask about.
 */
const TAG = 'BackgroundSession';

let running = false;
let runningContext: common.UIAbilityContext | null = null;

/** Whether a continuous task is currently held. */
export function backgroundSessionRunning(): boolean {
  return running;
}

/**
 * Ask for a continuous task. Safe to call more than once: a second call while one is held does
 * nothing, so the caller does not have to track state.
 */
export async function beginBackgroundSession(context: common.UIAbilityContext): Promise<boolean> {
  if (running) {
    return true;
  }
  try {
    const info: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: context.applicationInfo?.name ?? 'com.wenbin.rdremote',
        abilityName: 'EntryAbility'
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 0,
      actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
    };
    const agent: WantAgent = await wantAgent.getWantAgent(info);
    await backgroundTaskManager.startBackgroundRunning(
      context, backgroundTaskManager.BackgroundMode.DATA_TRANSFER, agent);
    running = true;
    runningContext = context;
    AppLog.i(TAG, 'continuous task started');
    return true;
  } catch (e) {
    // Expect permission or policy failures here (a device that does not allow the mode, or a build
    // without KEEP_BACKGROUND_RUNNING). The session keeps working while in the foreground -- a
    // background task is an improvement, not a precondition -- so this is logged, never surfaced.
    AppLog.w(TAG, 'could not start the continuous task: %{public}s',
      messageOf(e));
    return false;
  }
}

/** Release the task. Called when the session ends; a no-op when nothing is held. */
export async function endBackgroundSession(): Promise<void> {
  if (!running || runningContext === null) {
    return;
  }
  const context = runningContext;
  running = false;
  runningContext = null;
  try {
    await backgroundTaskManager.stopBackgroundRunning(context);
    AppLog.i(TAG, 'continuous task stopped');
  } catch (e) {
    AppLog.w(TAG, 'could not stop the continuous task: %{public}s',
      messageOf(e));
  }
}
