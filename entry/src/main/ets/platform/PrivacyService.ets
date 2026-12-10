/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { common } from '@kit.AbilityKit';
import { privacyManager } from '@kit.AppGalleryKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { AppLog } from '../common/AppLog';

/**
 * The store's hosted privacy statement, and the consent state that goes with it.
 *
 * This app uses AppGallery's 标准化隐私声明托管服务, so the statement lives on Huawei's side and the
 * first-launch dialog is drawn by the system. The rule that comes with that choice -- stated in the
 * privacy-manager guide -- is that the app must NOT show a privacy dialog of its own, or the release
 * review rejects it. So there is deliberately nothing here that pops a dialog: only reads for a
 * settings entry, and an explicit request when the user asks to see the statement again.
 *
 * Every call throws when the app does not use the service (1006700003), which on a development
 * build -- and on the emulator, where the service is not supported -- is the normal answer rather
 * than an error. That distinction is why the reads return `undefined` instead of a message.
 */
const TAG = 'Privacy';

/** A consent answer, as the app cares about it: agreed, not agreed, or never asked. */
export enum PrivacyState {
  /** The app does not use the hosted statement (development build, emulator, or not yet configured). */
  Unavailable,
  Agreed,
  Disagreed,
  /** The statement changed and has to be signed again. */
  NeedsResign
}

/** Whether the hosted statement is reachable at all. */
export function privacyAvailable(): boolean {
  try {
    const info: privacyManager.AppPrivacyMgmtInfo = privacyManager.getAppPrivacyMgmtInfo();
    return info.type === privacyManager.AppPrivacyMgmtType.FULL_MODE;
  } catch (e) {
    // 1006700003 = "the application does not use privacy manager service".
    AppLog.w(TAG, 'privacy service unavailable: %{public}s', describe(e));
    return false;
  }
}

/** The statement's URL, or empty when the service is not in use. */
export function privacyStatementUrl(): string {
  return linkFor(privacyManager.AppPrivacyLinkType.PRIVACY_STATEMENT_LINK);
}

/** The user agreement's URL, or empty when none was configured. */
export function userAgreementUrl(): string {
  return linkFor(privacyManager.AppPrivacyLinkType.USER_AGREEMENT_LINK);
}

function linkFor(kind: privacyManager.AppPrivacyLinkType): string {
  try {
    const info: privacyManager.AppPrivacyMgmtInfo = privacyManager.getAppPrivacyMgmtInfo();
    const links: privacyManager.AppPrivacyLink[] = info.privacyInfo;
    for (const link of links) {
      if (link.type === kind && link.url.length > 0) {
        return link.url;
      }
    }
  } catch (e) {
    AppLog.w(TAG, 'could not read the privacy links: %{public}s', describe(e));
  }
  return '';
}

/** What the user has signed, if anything. */
export function privacyState(): PrivacyState {
  try {
    const results: privacyManager.AppPrivacyResult[] = privacyManager.getAppPrivacyResult();
    let state = PrivacyState.Unavailable;
    for (const result of results) {
      if (result.type !== privacyManager.AppPrivacyType.PRIVACY_AGREEMENT) {
        continue;
      }
      if (result.result === privacyManager.AppPrivacyResultType.FULL_MODE_AGREED) {
        state = PrivacyState.Agreed;
      } else if (result.result === privacyManager.AppPrivacyResultType.REQUIRE_RESIGNING_VERSION_UPDATE) {
        // A changed statement outranks "agreed": that is the one state the user must act on.
        return PrivacyState.NeedsResign;
      } else if (state === PrivacyState.Unavailable) {
        state = PrivacyState.Disagreed;
      }
    }
    return state;
  } catch (e) {
    AppLog.w(TAG, 'could not read the privacy state: %{public}s', describe(e));
    return PrivacyState.Unavailable;
  }
}

/**
 * Ask the system to show its standard dialog again.
 *
 * Only for a user who explicitly asks (a settings action); the first-launch dialog is the system's
 * own and is not triggered from here.
 */
export async function requestConsent(context: common.UIAbilityContext): Promise<PrivacyState> {
  try {
    const result: privacyManager.ConsentResult =
      await privacyManager.requestAppPrivacyConsent(context);
    const results: privacyManager.AppPrivacyResult[] = result.results;
    for (const one of results) {
      if (one.type === privacyManager.AppPrivacyType.PRIVACY_AGREEMENT
        && one.result === privacyManager.AppPrivacyResultType.FULL_MODE_AGREED) {
        return PrivacyState.Agreed;
      }
    }
    return PrivacyState.Disagreed;
  } catch (e) {
    AppLog.w(TAG, 'privacy consent request failed: %{public}s', describe(e));
    return PrivacyState.Unavailable;
  }
}

/** Withdraw the recorded consent; the system dialog comes back on the next launch. */
export function revokeConsent(): boolean {
  try {
    privacyManager.disableService();
    AppLog.i(TAG, 'consent withdrawn');
    return true;
  } catch (e) {
    AppLog.w(TAG, 'could not withdraw consent: %{public}s', describe(e));
    return false;
  }
}

/** The dialog the user sees for a state, as a message key. */
export function privacyStateLabel(state: PrivacyState): Resource {
  switch (state) {
    case PrivacyState.Agreed:
      return $r('app.string.privacy_state_agreed');
    case PrivacyState.Disagreed:
      return $r('app.string.privacy_state_disagreed');
    case PrivacyState.NeedsResign:
      return $r('app.string.privacy_state_needs_resign');
    default:
      return $r('app.string.privacy_state_unavailable');
  }
}

function describe(e: Object): string {
  const error = e as BusinessError;
  return error !== undefined && error.code !== undefined
    ? `${error.code}: ${error.message}`
    : 'unknown';
}
