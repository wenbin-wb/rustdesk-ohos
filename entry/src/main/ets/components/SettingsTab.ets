/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * Settings: account, server, display, and what this build actually is.
 *
 * Every row is a plain row inside the platform's card style, so the card surface, its corner radius,
 * its press states and its inset dividers come from the component rather than from this file. A row
 * that does something carries an onClick and says so with the platform's own chevron; there are no
 * separate buttons, so every row has the same height, padding and press feedback.
 *
 * The order and the names follow the iOS client's settings, which is the reference for "all
 * features and APIs replicated": account first, then the one entry that covers the server, then
 * display, then what the build is.
 *
 * Rows are only added when they do something. The iOS client also lists a proxy, WebSocket, UDP
 * hole punching and a language picker, and none of those has an implementation on this port yet --
 * a row that opens nothing, or a switch that changes nothing, is worse than an absent one.
 */

import { AppLog } from '../common/AppLog';
import { ConfigManager, ServerConfig, ThemeChoice, UserProfile } from '../platform/ConfigStorage';
import { buildDiagnosticReport, saveDiagnosticReport } from '../platform/DiagnosticsReport';
import { ClipboardBridge } from '../platform/ClipboardBridge';
import { Breakpoint, observeBreakpoint, usesSideNavigation } from '../common/Breakpoint';
import {
  privacyAvailable, privacyState, privacyStateLabel, privacyStatementUrl, userAgreementUrl
} from '../platform/PrivacyService';
import {
  getCoreVersion, getBridgeVersion, getCoreBuildDate, getMyId,
  getUserDefaultOption, setUserDefaultOption,
  QUALITY_BEST, QUALITY_BALANCED, QUALITY_LOW, QUALITY_CUSTOM
} from '../platform/RustDeskBridge';
import { common, Want } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { promptAction } from '@kit.ArkUI';
import { applyTheme } from '../platform/ThemeService';
import { messageOf } from '../common/errors';
import { formatId } from '../common/PeerId';

const DOMAIN = 0x0000;
const TAG = 'RustDeskSettings';

/**
 * The gap between one section and the next, in vp.
 *
 * List's own `space` takes a number or a string rather than a resource, so this is the one layout
 * figure here that cannot come from the theme. It is the 12vp the address book already separates its
 * cards by.
 */
const LIST_GAP = 12;

/**
 * The core's default-option keys for the two preferences this page can set.
 *
 * These live in the *default* option store, not the global one, and the core spells them with
 * underscores there. A session's starting state comes from `UserDefaultConfig` -- see
 * `getUserDefaultOption` in RustDeskBridge -- so writing them as global options looked saved and
 * changed nothing about the next connection.
 */
const OPTION_DISABLE_CLIPBOARD = 'disable_clipboard';
const OPTION_LOCK_AFTER_SESSION_END = 'lock_after_session_end';
/** The key the session's own quality menu writes; see chooseQuality. */
const OPTION_IMAGE_QUALITY = 'image_quality';

/** Which of this page's sheets is up; see openSheet. */
const SHEET_LICENCE = 'licence';
const SHEET_THEME = 'theme';
const SHEET_QUALITY = 'quality';
const SHEET_DIAGNOSTICS = 'diagnostics';

/** Where a bug report goes. One place, so the row and any doc cannot disagree. */
const ISSUE_TRACKER_URL = 'https://github.com/wenbin-wb/rustdesk-ohos/issues';
const SHEET_DEFAULT_DISPLAY = 'default-display';
const SHEET_DEFAULT_POINTER = 'default-pointer';

/** Body height, in vp, of a picker dialog with three to four option rows. */
const PICKER_DIALOG_SHORT_VP = 300;

/** Body height, in vp, of the two pickers that are text to scroll (licences, diagnostics). */
const PICKER_DIALOG_TALL_VP = 640;

/**
 * Keys of the session defaults, shared with the session page.
 *
 * The values are the app's own, so they are spelled here and read back by the page that opens a
 * session; nothing stores them in the core's option map.
 */
const DEFAULT_DISPLAY_KEY = 'display-mode';
const DEFAULT_POINTER_KEY = 'pointer-mode';
const DEFAULT_MONITOR_KEY = 'quality-monitor';

/**
 * Keys for the session toggles a new session should start with.
 *
 * The values are the core's own option names, so applying one at the start of a session is the same
 * call the session's options panel makes -- there is no second vocabulary to keep in step.
 */
const DEFAULT_TOGGLE_CURSOR = 'show-remote-cursor';
const DEFAULT_TOGGLE_ZOOM_CURSOR = 'zoom-cursor';
const DEFAULT_TOGGLE_MUTE = 'disable-audio';

/** The pointer modes a session can start in. */
const POINTER_TOUCH = 'touch';
const POINTER_TRACKPAD = 'trackpad';

/** A core boolean option as the string the core stores it in. */
function optionValue(on: boolean): string {
  return on ? 'Y' : 'N';
}

/** Whether a core boolean option, as stored, is on. */
function isOptionOn(stored: string): boolean {
  return stored === 'Y' || stored === 'true';
}

@ComponentV2
export struct SettingsTab {
  @Require @Param userProfile: UserProfile;
  /** Shown for the current rendezvous/relay server. */
  @Require @Param serverLabel: ResourceStr;

  @Event onLogin: () => void = () => {};
  @Event onLogout: () => void = () => {};
  @Event onOpenServerSettings: () => void = () => {};

  /**
   * Bumped by the page when the server configuration changes.
   *
   * This tab's rows read the core in aboutToAppear, and a TabContent never runs that again -- so
   * saving a new server left the API server row showing the one the app launched with. Monitored
   * rather than re-read on every frame: the read is a synchronous native call.
   */
  @Param serverRevision: number = 0;

  @Local private coreVersion: string = '';
  @Local private bridgeVersion: string = '';
  @Local private buildDate: string = '';
  /** This device's own id, shown here now that the remote tab no longer carries a card for it. */
  @Local private myId: string = '';

  /** The theme in force, as a {@link ThemeChoice}. */
  @Local private themeChoice: number = ThemeChoice.System;
  /**
   * Which sheet this page has open, or empty for none.
   *
   * One value rather than a flag per sheet. ArkUI binds a single bindSheet per component -- when
   * three were chained here, only one of them worked, and the other two opened nothing at all.
   * Measured in this app once already, on the shell's overflow menu, which is why that one keeps
   * a single boolean plus a kind.
   */
  @Local private openSheet: string = '';

  /** The report as last built, for the view sheet. Filled when the sheet opens, not before. */
  @Local private diagnosticsText: string = '';

  /**
   * Whether a sheet is on screen, kept apart from which one it is.
   *
   * One value was enough until a sheet could be opened from a row the closing sheet had just been
   * covering: with visibility and content sharing a single value, clearing it on dismiss also
   * cleared the content of the sheet the user had just asked for, and the next open came up as an
   * empty card. Two values keep the content mounted through the dismiss animation, so a reopen has
   * something to draw.
   */
  @Local private sheetOpen: boolean = false;

  /** Width band of the window: decides sheet-versus-page for a picker. */
  @Local private breakpoint: Breakpoint = Breakpoint.Sm;

  /**
   * Which picker is open as a page instead of a sheet, or empty.
   *
   * Wide windows get the page. SheetOptions exposes height and preferType but no width, so a popup
   * sheet is whatever the platform shrink-wraps it to -- on a tablet a phone-sized column over a wide
   * empty window, which is the wrong shape for the window it sits in.
   */
  @Local private pagePicker: string = '';

  /** Id of the open picker dialog, or -1; needed to close it. */
  private pickerDialogId: number = -1;

  /** Bumped by every choice that a row displays; see RefreshableRows. */
  @Local private valuesRevision: number = 0;
  /** The quality a new session starts at, as the core stores it. */
  @Local private imageQuality: string = QUALITY_BALANCED;

  /**
   * The two session preferences that outlive a session.
   *
   * They are the core's own options, not a settings-page copy of them: the session's switch and
   * this one read and write the same keys, so the two screens cannot disagree, and a choice made
   * here is in force for the next connection without being re-applied.
   */
  @Local private clipboardOff: boolean = false;
  @Local private lockAfterEnd: boolean = false;

  /**
   * The defaults a new session starts from.
   *
   * Empty for the two choices means the user has not made one, so the session keeps its built-in
   * default and the row says what that is.
   */
  @Local private defaultDisplay: string = '';
  @Local private defaultPointer: string = '';
  @Local private defaultMonitor: boolean = false;
  @Local private defaultRemoteCursor: boolean = false;
  @Local private defaultZoomCursor: boolean = false;
  @Local private defaultMute: boolean = false;

  /** The scroller this page's Scroll uses; the shell binds it to the title bar's scroll effect. */
  scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    observeBreakpoint(this.getUIContext(), (bp: Breakpoint) => {
      this.breakpoint = bp;
      // A band change while a sheet is open would leave it open in the wrong shape.
      if (this.sheetOpen && usesSideNavigation(bp)) {
        this.pagePicker = this.openSheet;
        this.sheetOpen = false;
      }
    });
    this.loadCoreFacts();
    this.loadPreferences();
  }

  /**
   * The server configuration changed; re-read what came from the core.
   *
   * `monitor` is unused on purpose: the re-read takes the current values, it does not need the
   * before/after pair.
   */
  @Monitor('serverRevision')
  onServerChanged(monitor: IMonitor): void {
    if (this.serverRevision > 0) {
      this.loadCoreFacts();
    }
  }

  /**
   * The values that come from the core: versions, the API server, and the two switches.
   *
   * Split out because it is also run when the server settings dialog closes: the API server is
   * read from the core, and it is one of the things that dialog can change. Read only in
   * aboutToAppear -- which a TabContent runs once and never again -- the row went on showing the
   * API server the app launched with.
   */
  loadCoreFacts(): void {
    // Guarded: these run before the first frame, and a throwing bridge call there takes the
    // process down instead of leaving a blank row.
    try {
      this.coreVersion = getCoreVersion();
      this.bridgeVersion = getBridgeVersion();
      this.buildDate = getCoreBuildDate();
      this.myId = getMyId();
    } catch (e) {
      AppLog.w(TAG, 'core versions unavailable: %{public}s', messageOf(e));
    }

    // Read from the core's own option store, not from a preference of this page: these are the
    // values a session acts on, and a switch here has to change that behaviour rather than record
    // an intention. The toggle API needs a live session; the option store does not, and it is what
    // the core falls back to when a session has no explicit value.
    try {
      this.clipboardOff = isOptionOn(getUserDefaultOption(OPTION_DISABLE_CLIPBOARD));
      this.lockAfterEnd = isOptionOn(getUserDefaultOption(OPTION_LOCK_AFTER_SESSION_END));
    } catch (e) {
      AppLog.w(TAG, 'session preferences unavailable: %{public}s', messageOf(e));
    }
  }

  /** The values this page owns: the theme choice and the default quality. */
  private loadPreferences(): void {
    // The row has to show what was chosen, not this component's default: the theme is applied to
    // the application at launch, so a page that reported "follow system" while the app was dark
    // would be describing a different setting from the one in force.
    ConfigManager.getInstance().getThemeChoice().then((stored: number) => {
      this.themeChoice = stored;
      this.valuesRevision++;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the theme choice: %{public}s', messageOf(e));
    });

    try {
      const quality = getUserDefaultOption(OPTION_IMAGE_QUALITY);
      if (quality.length > 0) {
        this.imageQuality = quality;
      }
    } catch (e) {
      AppLog.w(TAG, 'quality preference unavailable: %{public}s', messageOf(e));
    }

    const config = ConfigManager.getInstance();
    config.getSessionDefault(DEFAULT_DISPLAY_KEY).then((stored: string) => {
      this.defaultDisplay = stored;
      this.valuesRevision++;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the default display mode: %{public}s', messageOf(e));
    });
    config.getSessionDefault(DEFAULT_POINTER_KEY).then((stored: string) => {
      this.defaultPointer = stored;
      this.valuesRevision++;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the default pointer mode: %{public}s', messageOf(e));
    });
    config.getSessionDefault(DEFAULT_MONITOR_KEY).then((stored: string) => {
      this.defaultMonitor = stored === '1';
      this.valuesRevision++;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the default monitor setting: %{public}s', messageOf(e));
    });
    config.getSessionDefault(DEFAULT_TOGGLE_CURSOR).then((stored: string) => {
      this.defaultRemoteCursor = stored === '1';
      this.valuesRevision++;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the default cursor setting: %{public}s', messageOf(e));
    });
    config.getSessionDefault(DEFAULT_TOGGLE_ZOOM_CURSOR).then((stored: string) => {
      this.defaultZoomCursor = stored === '1';
      this.valuesRevision++;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the default zoom-cursor setting: %{public}s',
        messageOf(e));
    });
    config.getSessionDefault(DEFAULT_TOGGLE_MUTE).then((stored: string) => {
      this.defaultMute = stored === '1';
      this.valuesRevision++;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the default audio setting: %{public}s', messageOf(e));
    });
  }

  /**
   * The page, as the platform's own settings are built.
   *
   * A List of ListItemGroups in the platform's card style, each section introduced by a heading row
   * that sits ABOVE its card. The heading is a list item of its own and deliberately NOT the group's
   * `header`: the card surface is painted on the group node, and a group's bounds include its header,
   * so a group header is drawn inside the card. That is what this page did, and it is why the category
   * read as part of the card rather than as the title of the section under it.
   *
   * The card style also insets the group by 12vp on each side on top of the page padding the list
   * already applies -- 28vp in all, which made every card on this page narrower than every other
   * surface in the app and left its rows short of room. That inset is cleared, so the card's edge is
   * on the page's own 16vp line and the card is as wide as the page allows.
   *
   * The rows are plain rows inside it: a label, a value, and the platform's own chevron when the row
   * leads somewhere.
   */
  build() {
    this.buildSettingsList()
  }

  @Builder
  private buildSettingsList() {
    // Still a List: `ListItem` and `ListItemGroup` are only legal inside one, and they are what
    // give this page the platform's card sections. What was wrong was not the List but that the
    // shell never knew about it -- see Index.settingsScroller. With the scroller handed to
    // `bindToScrollable`, the title bar's scroll effect engages here exactly as on the other two
    // tabs, and the height is left to the slot so the last card does not run under the bar.
    List({ space: LIST_GAP, scroller: this.scroller }) {
      ListItem() {
        this.sectionHeader($r('app.string.settings_account'))
      }
      ListItemGroup({ style: ListItemGroupStyle.NONE }) {
        ListItem() {
          this.accountRow()
        }
      }
      .margin({ left: 0, right: 0 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
      .divider(this.rowDivider())

      ListItem() {
        this.sectionHeader($r('app.string.settings_server'))
      }
      ListItemGroup({ style: ListItemGroupStyle.NONE }) {
        // One row, as the iOS client has: it is one thing to configure, and its four fields belong
        // together in the panel behind it.
        ListItem() {
          this.infoRow($r('app.string.settings_server_entry'), this.serverLabel,
            () => { this.onOpenServerSettings(); })
        }
      }
      .margin({ left: 0, right: 0 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
      .divider(this.rowDivider())

      ListItem() {
        this.sectionHeader($r('app.string.settings_display'))
      }
      ListItemGroup({ style: ListItemGroupStyle.NONE }) {
  ForEach([this.valuesRevision], (revision: number) => {
          ListItem() {
            this.themeRow()
          }
          // The quality a new session starts at.
          //
          // The core already stores this: the session's own quality menu writes it to the client
          // config, and the next session reads it back. What was missing was a way to see or set it
          // without starting a session first (#47). The sheet writes the same key, so the two agree.
          ListItem() {
            this.qualityRow()
          }
  }, (revision: number) => revision.toString())
      }
      .margin({ left: 0, right: 0 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
      .divider(this.rowDivider())

      ListItem() {
        this.sectionHeader($r('app.string.settings_session_defaults'))
      }
      ListItemGroup({ style: ListItemGroupStyle.NONE }) {
  ForEach([this.valuesRevision], (revision: number) => {
          // What a new session starts from, as opposed to what this session is doing right now.
          //
          // These were only reachable from a session's own panel, which meant the same two choices had
          // to be made again every time a device was connected to -- and a user who wants the trackpad
          // and a filled screen wants them on every session, not once.
          ListItem() {
            this.defaultPointerRow()
          }
          ListItem() {
            this.defaultDisplayRow()
          }
          ListItem() {
            this.switchRow($r('app.string.option_show_quality_monitor'), this.defaultMonitor,
              $r('app.string.settings_default_monitor_hint'),
              (on: boolean) => {
                this.defaultMonitor = on;
                this.valuesRevision++;
                this.saveDefaultToggle(DEFAULT_MONITOR_KEY, on);
              })
          }
          ListItem() {
            this.switchRow($r('app.string.option_show_remote_cursor'), this.defaultRemoteCursor,
              $r('app.string.settings_default_cursor_hint'),
              (on: boolean) => {
                this.defaultRemoteCursor = on;
                this.valuesRevision++;
                this.saveDefaultToggle(DEFAULT_TOGGLE_CURSOR, on);
              })
          }
          ListItem() {
            this.switchRow($r('app.string.option_zoom_cursor'), this.defaultZoomCursor,
              $r('app.string.settings_default_zoom_cursor_hint'),
              (on: boolean) => {
                this.defaultZoomCursor = on;
                this.valuesRevision++;
                this.saveDefaultToggle(DEFAULT_TOGGLE_ZOOM_CURSOR, on);
              })
          }
          ListItem() {
            this.switchRow($r('app.string.settings_default_mute'), this.defaultMute,
              $r('app.string.settings_default_mute_hint'),
              (on: boolean) => {
                this.defaultMute = on;
                this.valuesRevision++;
                this.saveDefaultToggle(DEFAULT_TOGGLE_MUTE, on);
              })
          }
  }, (revision: number) => revision.toString())
      }
      .margin({ left: 0, right: 0 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
      .divider(this.rowDivider())

      ListItem() {
        this.sectionHeader($r('app.string.settings_behaviour'))
      }
      ListItemGroup({ style: ListItemGroupStyle.NONE }) {
  ForEach([this.valuesRevision], (revision: number) => {
          ListItem() {
            this.switchRow($r('app.string.settings_clipboard'), this.clipboardOff,
              $r('app.string.settings_clipboard_hint'),
              (on: boolean) => {
                this.setPreference(OPTION_DISABLE_CLIPBOARD, on,
                  (stored: boolean) => { this.clipboardOff = stored; this.valuesRevision++; });
              })
          }
          ListItem() {
            this.switchRow($r('app.string.settings_lock_after_end'), this.lockAfterEnd,
              $r('app.string.settings_lock_after_end_hint'),
              (on: boolean) => {
                this.setPreference(OPTION_LOCK_AFTER_SESSION_END, on,
                  (stored: boolean) => { this.lockAfterEnd = stored; this.valuesRevision++; });
              })
          }
  }, (revision: number) => revision.toString())
      }
      .margin({ left: 0, right: 0 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
      .divider(this.rowDivider())

      ListItem() {
        this.sectionHeader($r('app.string.settings_feedback'))
      }
      ListItemGroup({ style: ListItemGroupStyle.NONE }) {
        // Three ways out of a problem, in the order they help: a file to attach, text to paste, and
        // the issue tracker. The first two were impossible before -- the app logged through hilog,
        // which needs a debug connection, so a user reporting a fault had nothing to send.
        ListItem() {
          this.infoRow($r('app.string.settings_view_diagnostics'),
            $r('app.string.settings_view_diagnostics_hint'),
            () => {
              this.diagnosticsText = buildDiagnosticReport().text;
              this.openPicker(SHEET_DIAGNOSTICS);
            })
        }
        ListItem() {
          this.infoRow($r('app.string.settings_export_logs'),
            $r('app.string.settings_export_logs_hint'),
            () => { this.exportDiagnostics(); })
        }
        ListItem() {
          this.infoRow($r('app.string.settings_copy_diagnostics'),
            $r('app.string.settings_copy_diagnostics_hint'),
            () => { this.copyDiagnostics(); })
        }
        ListItem() {
          this.infoRow($r('app.string.settings_store_review'),
            $r('app.string.settings_store_review_hint'),
            () => { this.openStoreReview(); })
        }
        ListItem() {
          this.infoRow($r('app.string.settings_report_issue'),
            $r('app.string.settings_report_issue_hint'),
            () => { this.openIssueTracker(); })
        }
      }
      .margin({ left: 0, right: 0 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
      .divider(this.rowDivider())

      ListItem() {
        this.sectionHeader($r('app.string.settings_about'))
      }
      ListItemGroup({ style: ListItemGroupStyle.NONE }) {
        // The statement and the agreement live on AppGallery's side (see PrivacyService): the app
        // shows their addresses and opens them, rather than shipping a copy of the text that would
        // go stale against the hosted version.
        ListItem() {
          this.infoRow($r('app.string.settings_privacy_policy'), this.privacyPolicyValue(),
            () => { this.openPrivacyStatement(); })
        }
        ListItem() {
          this.infoRow($r('app.string.settings_user_agreement'), this.userAgreementValue(),
            () => { this.openUserAgreement(); })
        }
        ListItem() {
          // A short label and the detail in the value. The label used to be the full
          // "开源许可与第三方声明", which cannot fit the half a row gives it beside a value and was
          // shown truncated to "开源许可与第三方..." -- a row that never says what it is.
          this.infoRow($r('app.string.settings_licence'),
            $r('app.string.settings_licence_hint'),
            () => { this.openPicker(SHEET_LICENCE); })
        }
      }
      .margin({ left: 0, right: 0 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
      .divider(this.rowDivider())

      ListItem() {
        this.sectionHeader($r('app.string.settings_system'))
      }
      ListItemGroup({ style: ListItemGroupStyle.NONE }) {
        ListItem() {
          // This device's own id, moved here from the remote tab: that page is about the devices it
          // connects to, and a card headed "本机" above them was the one row on it that did not act
          // on anything. It is still the id another client needs on the other side, so a tap copies
          // it -- but the row says how to read it rather than advertising a service this build does
          // not run.
          this.infoRow($r('app.string.home_this_device_id_label'),
            this.myId.length > 0 ? formatId(this.myId) : '—',
            () => { this.copyLocalId(); })
        }
        ListItem() {
          this.infoRow($r('app.string.settings_core_version'),
            this.coreVersion.length > 0 ? this.coreVersion : '—')
        }
        ListItem() {
          this.infoRow($r('app.string.settings_bridge_version'),
            this.bridgeVersion.length > 0 ? this.bridgeVersion : '—')
        }
        ListItem() {
          // From the device, not from a string: the app now runs on both an arm64 phone and an
          // x86_64 emulator, and a fixed "HarmonyOS (AArch64)" line was reporting the wrong
          // architecture on half of them.
          this.infoRow($r('app.string.settings_arch'), $r('app.string.settings_arch_format', this.archName()))
        }
        if (this.buildDate.length > 0) {
          ListItem() {
            this.infoRow($r('app.string.settings_build'), this.buildDate)
          }
        }
        // The API server's host:port is deliberately not printed on this page: it can be a
        // self-hosted address, and a screenshot would leak it. It stays in the server settings
        // dialog's fields, where the user entered it.
        // This device's own id is shown above, as a copyable row rather than a service: the app is
        // a client only, so the id identifies this device on the other side and nothing can reach
        // it here. See FEATURE_PARITY.md.
      }
      .margin({ left: 0, right: 0 })
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
      .divider(this.rowDivider())
    }
    .width('100%')
    // No horizontal padding: the shell already insets every tab's content by the page padding,
    // and adding it again here put the cards 32vp from the edge where the system's own are at 16.
    .padding({
      top: $r('app.float.space_sm'),
      bottom: $r('app.float.space_xl')
    })
    .scrollBar(BarState.Off)
    // One bindSheet, whose content follows one value. Chaining a bindSheet per sheet looked
    // natural and silently cost two of the three: the framework binds a single one per component,
    // so the licence and the quality picker opened nothing at all.
    .bindSheet(this.sheetOpen, this.buildSheet(), {
      height: this.openSheet === SHEET_LICENCE || this.openSheet === SHEET_DIAGNOSTICS
        ? SheetSize.LARGE : SheetSize.MEDIUM,
      dragBar: false,
      // A bottom sheet below 600vp, a floating panel above it: the platform picks by itself.
      preferType: SheetType.POPUP,
      showClose: true,
      onDisappear: () => {
        // Not while another sheet is already being shown: that one owns the content now, and
        // clearing it here is what drew an empty card over it.
        if (this.sheetOpen) {
          return;
        }
        this.openSheet = '';
      }
    })
  }

  /** Whichever of this page's sheets is up. */
  /** Open a picker in the shape the window calls for. */
  private openPicker(kind: string): void {
    if (usesSideNavigation(this.breakpoint)) {
      // openSheet carries the body as well: buildSheet dispatches on it, and the dialog reuses that
      // body so the two shapes cannot drift apart.
      this.openSheet = kind;
      this.pagePicker = kind;
      this.openPickerDialog();
      return;
    }
    this.openSheet = kind;
    this.sheetOpen = true;
  }

  /**
   * A picker as a centred dialog, opened with the official custom-dialog API.
   *
   * BaseDialogOptions carries a width, which is exactly what the system sheet would not give us:
   * SheetOptions offers height and preferType only, so a POPUP sheet shrink-wrapped to phone size on
   * a tablet. The content is a plain builder -- the dialog draws the surface, the shadow and the
   * scrim itself.
   */
  private openPickerDialog(): void {
    const prompt = this.getUIContext().getPromptAction();
    prompt.openCustomDialog({
      builder: () => {
        this.buildPickerDialogContent()
      },
      width: this.dialogWidth(),
      alignment: DialogAlignment.Center,
      autoCancel: true,
      // No fixed height: the dialog wraps the picker's rows.
      cornerRadius: $r('app.float.radius_sheet'),
      backgroundColor: $r('app.color.bg_card'),
      onWillDismiss: () => {
        this.pickerDialogId = -1;
        this.pagePicker = '';
      }
    }).then((id: number) => {
      this.pickerDialogId = id;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not open the picker dialog: %{public}s', messageOf(e));
      this.pagePicker = '';
    });
  }

  /** Close whichever picker dialog is open, if any. */
  private closePickerDialog(): void {
    if (this.pickerDialogId < 0) {
      return;
    }
    const id = this.pickerDialogId;
    this.pickerDialogId = -1;
    try {
      this.getUIContext().getPromptAction().closeCustomDialog(id);
    } catch (e) {
      AppLog.w(TAG, 'could not close the picker dialog: %{public}s', messageOf(e));
    }
  }

  /**
   * The dialog's content: a heading, a close control, and the picker body the sheet also uses.
   *
   * The body draws its own title on a phone sheet; here that title is dropped so the dialog shows one
   * heading rather than two.
   */
  @Builder
  private buildPickerDialogContent() {
    Column({ space: $r('app.float.space_md') }) {
      Row({ space: $r('app.float.space_sm') }) {
        Blank()
          .layoutWeight(1)
        Button({ type: ButtonType.Circle }) {
          SymbolGlyph($r('sys.symbol.xmark'))
            .fontSize($r('app.float.font_body'))
            .fontColor([$r('app.color.text_secondary')])
        }
        .width($r('app.float.control_height'))
        .height($r('app.float.control_height'))
        .backgroundColor(Color.Transparent)
        .accessibilityText($r('app.string.picker_close'))
        .onClick(() => {
          this.pagePicker = '';
          this.closePickerDialog();
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // The dialog's height is its content's (BaseDialogOptions exposes no height), and the picker
      // bodies are written for a sheet: their height('100%') has to be given a parent that decides.
      Column() {
        this.buildSheet()
      }
      .width('100%')
      .height(this.pickerContentHeight())
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding($r('app.float.space_lg'))
  }

  /**
   * Height of the dialog's body, in vp.
   *
   * Row count, not a fixed dialog size: the four short pickers have three to four options, while the
   * licences and the diagnostics report are text to scroll and take most of the window.
   */
  private pickerContentHeight(): number {
    switch (this.pagePicker) {
      case SHEET_LICENCE:
      case SHEET_DIAGNOSTICS:
        return PICKER_DIALOG_TALL_VP;
      default:
        return PICKER_DIALOG_SHORT_VP;
    }
  }

  /** How wide the dialog may be: a wide window does not want a stamp, a phone never gets here. */
  private dialogWidth(): number {
    if (this.breakpoint === Breakpoint.Xl) {
      return 640;
    }
    return this.breakpoint === Breakpoint.Lg ? 560 : 420;
  }

  /** The page's heading, so the user can tell which picker they are in. */
  private pickerTitle(): Resource {
    switch (this.pagePicker) {
      case SHEET_QUALITY:
        return $r('app.string.settings_quality');
      case SHEET_THEME:
        return $r('app.string.settings_theme');
      case SHEET_DEFAULT_POINTER:
        return $r('app.string.settings_default_pointer');
      case SHEET_DEFAULT_DISPLAY:
        return $r('app.string.settings_default_display');
      case SHEET_LICENCE:
        return $r('app.string.settings_licence');
      default:
        return $r('app.string.settings_view_diagnostics');
    }
  }

  @Builder
  private buildSheet() {
    if (this.openSheet === SHEET_LICENCE) {
      this.buildLicenceSheet()
    } else if (this.openSheet === SHEET_THEME) {
      this.buildThemePicker()
    } else if (this.openSheet === SHEET_QUALITY) {
      this.buildQualityPicker()
    } else if (this.openSheet === SHEET_DEFAULT_POINTER) {
      this.buildDefaultPointerPicker()
    } else if (this.openSheet === SHEET_DEFAULT_DISPLAY) {
      this.buildDefaultDisplayPicker()
    } else if (this.openSheet === SHEET_DIAGNOSTICS) {
      this.buildDiagnosticsView()
    }
  }

  /**
   * The licences, and the fact that this is not the official client.
   *
   * The app is redistributed under AGPL-3.0, which obliges it to carry the licence and to say where
   * the corresponding source is. Saying so inside the app rather than only in the repository is the
   * difference between meeting that and looking like it does: a user who installs the package never
   * sees the repository.
   */
  @Builder
  private buildLicenceSheet() {
    Column({ space: $r('app.float.space_md') }) {
      Text($r('app.string.licence_title'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        .padding({ top: $r('app.float.sheet_top_inset') })

      Scroll() {
        Text($r('app.string.licence_body'))
          .fontSize($r('app.float.font_body_small'))
          .fontColor($r('app.color.text_body'))
          .lineHeight(22)
          .width('100%')
          .textAlign(TextAlign.Start)
          // Selectable, so the source URL can be copied out of the sheet without a second handler.
          .copyOption(CopyOptions.LocalDevice)
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Auto)
      .width('100%')
    }
    .width('100%')
    .padding($r('app.float.space_lg'))
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * The theme chooser.
   *
   * The three choices the platform defines: the system's own setting, or one of the two fixed
   * modes. "Follow the system" is the default because it is the only one that cannot be wrong
   * about the user's intent.
   */
  /**
   * The quality a new session starts at.
   *
   * One of the core's own three names, plus the custom value the session menu can produce. Read
   * from the client config rather than from a preference here, because that is where the session
   * menu writes it and a second copy would be a second truth.
   */
  @Builder
  private buildQualityPicker() {
    Column({ space: $r('app.float.space_md') }) {
      Text($r('app.string.settings_quality'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        .padding({ top: $r('app.float.sheet_top_inset') })

      List({ space: 0 }) {
        ListItemGroup({ style: ListItemGroupStyle.NONE }) {
          ForEach(this.qualityOptions(), (option: QualityOption) => {
            ListItem() {
              Row({ space: $r('app.float.space_md') }) {
                Column({ space: $r('app.float.space_xxs') }) {
                  Text(option.label)
                    .fontSize($r('app.float.font_body'))
                    .fontColor($r('app.color.text_title'))
                  Text(option.hint)
                    .fontSize($r('app.float.font_caption'))
                    .fontColor($r('app.color.text_secondary'))
                    .maxLines(2)
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)

                Radio({ value: option.value, group: 'settings-quality' })
                  .checked(this.imageQuality === option.value)
                  .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
                  .onChange((isChecked: boolean) => {
                    if (isChecked && this.imageQuality !== option.value) {
                      this.chooseQuality(option.value);
                    }
                  })
              }
              .width('100%')
              .padding({
                left: $r('app.float.space_md'), right: $r('app.float.space_md'),
                top: $r('app.float.space_md'), bottom: $r('app.float.space_md')
              })
              .onClick(() => {
                if (this.imageQuality !== option.value) {
                  this.chooseQuality(option.value);
                }
              })
            }
          }, (option: QualityOption) => option.value)
        }
        .margin({ left: 0, right: 0 })
        .backgroundColor($r('app.color.bg_card'))
        .borderRadius($r('app.float.radius_card'))
        .divider(this.rowDivider())
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({
      left: $r('app.float.space_lg'),
      right: $r('app.float.space_lg'),
      bottom: $r('app.float.space_xl')
    })
  }

  /** The three qualities the core names, with what each is for. */
  private qualityOptions(): QualityOption[] {
    return [
      { value: QUALITY_LOW, label: $r('app.string.quality_low'),
        hint: $r('app.string.quality_low_hint') },
      { value: QUALITY_BALANCED, label: $r('app.string.quality_balanced'),
        hint: $r('app.string.quality_balanced_hint') },
      { value: QUALITY_BEST, label: $r('app.string.quality_best'),
        hint: $r('app.string.quality_best_hint') }
    ];
  }

  /** What the row says: the chosen quality, or the core's default when it has never been set. */
  private qualityLabel(): ResourceStr {
    switch (this.imageQuality) {
      case QUALITY_LOW: return $r('app.string.quality_low');
      case QUALITY_BEST: return $r('app.string.quality_best');
      case QUALITY_CUSTOM: return $r('app.string.quality_custom');
      case QUALITY_BALANCED: return $r('app.string.quality_balanced');
      default: return $r('app.string.quality_balanced');
    }
  }

  /**
   * Write the default quality.
   *
   * The same option key the session menu writes, so a choice made here is what the next session
   * starts with -- which is the whole point of a default. Read back rather than assumed, so the
   * row cannot show something the core did not take.
   */
  private chooseQuality(value: string): void {
    try {
      setUserDefaultOption(OPTION_IMAGE_QUALITY, value);
      this.imageQuality = getUserDefaultOption(OPTION_IMAGE_QUALITY);
    } catch (e) {
      AppLog.w(TAG, 'could not store the quality: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.settings_save_failed') });
    }
    this.sheetOpen = false;
  }

  /**
   * The report itself, in the app, before any file is involved.
   *
   * The export asks the user to save a file and then find an app to send it with; this shows the
   * same text so the one line that matters can be read out, photographed or copied without leaving
   * the page. Monospaced and scrollable, because a log is read in columns.
   */
  @Builder
  private buildDiagnosticsView() {
    Column({ space: $r('app.float.space_md') }) {
      Row({ space: $r('app.float.space_sm') }) {
        Text($r('app.string.settings_view_diagnostics'))
          .fontSize($r('app.float.font_title'))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_title'))
          .layoutWeight(1)

        Button($r('app.string.settings_copy_diagnostics'))
          .height($r('app.float.control_height'))
          .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.brand_text'))
          .backgroundColor($r('app.color.bg_subtle'))
          .borderRadius($r('app.float.radius_control'))
          .onClick(() => {
            this.copyDiagnostics();
          })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ top: $r('app.float.sheet_top_inset') })

      List() {
        ListItem() {
          Text(this.diagnosticsText)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_body'))
            .fontFamily('HarmonyOS Sans Mono')
            .width('100%')
            .textAlign(TextAlign.Start)
            .copyOption(CopyOptions.LocalDevice)
        }
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Auto)
      .padding($r('app.float.space_md'))
      .backgroundColor($r('app.color.bg_card'))
      .borderRadius($r('app.float.radius_card'))
    }
    .width('100%')
    .height('100%')
    .padding({
      left: $r('app.float.space_lg'), right: $r('app.float.space_lg'),
      bottom: $r('app.float.space_lg')
    })
  }

  /** The pointer mode a new session starts in. */
  @Builder
  private buildDefaultPointerPicker() {
    Column({ space: $r('app.float.space_md') }) {
      Text($r('app.string.settings_default_pointer'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        .padding({ top: $r('app.float.sheet_top_inset') })

      List({ space: 0 }) {
        ListItemGroup({ style: ListItemGroupStyle.NONE }) {
          ListItem() {
            Row({ space: $r('app.float.space_md') }) {
              Column({ space: $r('app.float.space_xxs') }) {
                Text($r('app.string.pointer_trackpad'))
                  .fontSize($r('app.float.font_body'))
                  .fontColor($r('app.color.text_title'))
                Text($r('app.string.pointer_trackpad_desc'))
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(2)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Radio({ value: 'trackpad', group: 'settings-pointer' })
                .checked(this.defaultPointer === POINTER_TRACKPAD)
                .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
                .onChange((isChecked: boolean) => {
                  if (isChecked && this.defaultPointer !== POINTER_TRACKPAD) {
                    this.chooseDefaultPointer(POINTER_TRACKPAD);
                  }
                })
            }
            .width('100%')
            .constraintSize({ minHeight: $r('app.float.row_height') })
            .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md'),
              top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs') })
            .onClick(() => {
              if (this.defaultPointer !== POINTER_TRACKPAD) {
                this.chooseDefaultPointer(POINTER_TRACKPAD);
              }
            })
          }
          ListItem() {
            Row({ space: $r('app.float.space_md') }) {
              Column({ space: $r('app.float.space_xxs') }) {
                Text($r('app.string.pointer_touch'))
                  .fontSize($r('app.float.font_body'))
                  .fontColor($r('app.color.text_title'))
                Text($r('app.string.pointer_touch_desc'))
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.text_secondary'))
                  .maxLines(2)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Radio({ value: 'touchscreen', group: 'settings-pointer' })
                .checked(this.defaultPointer !== POINTER_TRACKPAD)
                .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
                .onChange((isChecked: boolean) => {
                  if (isChecked && this.defaultPointer === POINTER_TRACKPAD) {
                    this.chooseDefaultPointer(POINTER_TOUCH);
                  }
                })
            }
            .width('100%')
            .constraintSize({ minHeight: $r('app.float.row_height') })
            .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md'),
              top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs') })
            .onClick(() => {
              if (this.defaultPointer !== POINTER_TOUCH) {
                this.chooseDefaultPointer(POINTER_TOUCH);
              }
            })
          }
        }
        .margin({ left: 0, right: 0 })
        .backgroundColor($r('app.color.bg_card'))
        .borderRadius($r('app.float.radius_card'))
        .divider(this.rowDivider())
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({
      left: $r('app.float.space_lg'),
      right: $r('app.float.space_lg'),
      bottom: $r('app.float.space_lg')
    })
  }

  /** How a new session fits the peer's desktop into the screen. */
  @Builder
  private buildDefaultDisplayPicker() {
    Column({ space: $r('app.float.space_md') }) {
      Text($r('app.string.settings_default_display'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        .padding({ top: $r('app.float.sheet_top_inset') })

      List({ space: 0 }) {
        ListItemGroup({ style: ListItemGroupStyle.NONE }) {
          ListItem() {
            this.defaultDisplayOption($r('app.string.display_fit'), '0')
          }
          ListItem() {
            this.defaultDisplayOption($r('app.string.display_fill'), '1')
          }
          ListItem() {
            this.defaultDisplayOption($r('app.string.display_original'), '2')
          }
          ListItem() {
            // The last custom scale the user pinched to; the session page stores it alongside
            // this mode. It is a real choice now, not a mode a new session could not start from.
            this.defaultDisplayOption($r('app.string.display_custom'), '3')
          }
        }
        .margin({ left: 0, right: 0 })
        .backgroundColor($r('app.color.bg_card'))
        .borderRadius($r('app.float.radius_card'))
        .divider(this.rowDivider())
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({
      left: $r('app.float.space_lg'),
      right: $r('app.float.space_lg'),
      bottom: $r('app.float.space_lg')
    })
  }

  /** One fit choice in the default-display picker. */
  @Builder
  private defaultDisplayOption(label: ResourceStr, value: string) {
    Row({ space: $r('app.float.space_md') }) {
      Text(label)
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.text_title'))
        .layoutWeight(1)
      // "Custom" uses the scale the last session was pinched to; see buildDefaultDisplayPicker.
      Radio({ value: value, group: 'settings-display' })
        .checked(this.effectiveDefaultDisplay() === value)
        .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
        .onChange((isChecked: boolean) => {
          if (isChecked && this.effectiveDefaultDisplay() !== value) {
            this.chooseDefaultDisplay(value);
          }
        })
    }
    .width('100%')
    .height($r('app.float.row_height'))
    .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
    .onClick(() => {
      if (this.effectiveDefaultDisplay() !== value) {
        this.chooseDefaultDisplay(value);
      }
    })
  }

  /** The fit a new session would start with, whether chosen or still the built-in one. */
  private effectiveDefaultDisplay(): string {
    if (this.defaultDisplay.length === 0) {
      // The session page's own default; see RemoteSessionPage's DISPLAY_FIT.
      return '0';
    }
    return this.defaultDisplay;
  }

  /** Store one session-toggle default, and say so if the store refuses it. */
  private saveDefaultToggle(key: string, on: boolean): void {
    ConfigManager.getInstance().setSessionDefault(key, on ? '1' : '0').catch((e: Object) => {
      AppLog.w(TAG, 'could not store the default %{public}s: %{public}s', key,
        messageOf(e));
    });
  }

  private chooseDefaultDisplay(value: string): void {
    this.defaultDisplay = value;
    this.valuesRevision++;
    this.sheetOpen = false;
    ConfigManager.getInstance().setSessionDefault(DEFAULT_DISPLAY_KEY, value).catch((e: Object) => {
      AppLog.w(TAG, 'could not store the default display mode: %{public}s', messageOf(e));
    });
  }

  private chooseDefaultPointer(value: string): void {
    this.defaultPointer = value;
    this.valuesRevision++;
    this.sheetOpen = false;
    ConfigManager.getInstance().setSessionDefault(DEFAULT_POINTER_KEY, value).catch((e: Object) => {
      AppLog.w(TAG, 'could not store the default pointer mode: %{public}s', messageOf(e));
    });
  }

  /** The pointer row's value. */
  private defaultPointerLabel(): ResourceStr {
    return this.defaultPointer === POINTER_TRACKPAD
      ? $r('app.string.pointer_trackpad')
      : $r('app.string.pointer_touch');
  }

  /** The fit row's value. */
  private defaultDisplayLabel(): ResourceStr {
    switch (this.effectiveDefaultDisplay()) {
      case '1': return $r('app.string.display_fill');
      case '2': return $r('app.string.display_original');
      case '3': return $r('app.string.display_custom');
      default: return $r('app.string.display_fit');
    }
  }

  @Builder
  private buildThemePicker() {
    Column({ space: $r('app.float.space_md') }) {
      // Clears the sheet's own close control, as everywhere else a sheet is used.
      Text($r('app.string.settings_theme'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        .padding({ top: $r('app.float.sheet_top_inset') })

      List({ space: 0 }) {
        ListItemGroup({ style: ListItemGroupStyle.NONE }) {
          ForEach(this.themeOptions(), (option: ThemeOption) => {
            ListItem() {
              Row({ space: $r('app.float.space_md') }) {
                Text(option.label)
                  .fontSize($r('app.float.font_body'))
                  .fontColor($r('app.color.text_title'))
                  .layoutWeight(1)
                Radio({ value: option.value.toString(), group: 'settings-theme' })
                  .checked(this.themeChoice === option.value)
                  .radioStyle({ checkedBackgroundColor: $r('app.color.brand') })
                  .onChange((isChecked: boolean) => {
                    if (isChecked && this.themeChoice !== option.value) {
                      this.chooseTheme(option.value);
                    }
                  })
              }
              .width('100%')
              .height($r('app.float.row_height'))
              .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
              .onClick(() => {
                if (this.themeChoice !== option.value) {
                  this.chooseTheme(option.value);
                }
              })
            }
          }, (option: ThemeOption) => option.value.toString())
        }
        .margin({ left: 0, right: 0 })
        .backgroundColor($r('app.color.bg_card'))
        .borderRadius($r('app.float.radius_card'))
        .divider(this.rowDivider())
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({
      left: $r('app.float.space_lg'),
      right: $r('app.float.space_lg'),
      top: $r('app.float.space_md'),
      bottom: $r('app.float.space_xl')
    })
  }

  private themeOptions(): ThemeOption[] {
    return [
      { value: ThemeChoice.System, label: $r('app.string.settings_theme_system') },
      { value: ThemeChoice.Light, label: $r('app.string.settings_theme_light') },
      { value: ThemeChoice.Dark, label: $r('app.string.settings_theme_dark') }
    ];
  }

  /** What the theme row currently says. */
  private themeLabel(): ResourceStr {
    for (const option of this.themeOptions()) {
      if (option.value === this.themeChoice) {
        return option.label;
      }
    }
    return $r('app.string.settings_theme_system');
  }

  /**
   * Apply and remember a theme.
   *
   * Applied first so the screen changes under the user's finger, then stored. A failed write costs
   * the choice at the next launch, which is worth less than a tap that appears to do nothing.
   */
  private chooseTheme(choice: number): void {
    this.themeChoice = choice;
    this.valuesRevision++;
    this.sheetOpen = false;
    const context: common.Context | undefined = this.getUIContext().getHostContext();
    if (context !== undefined) {
      applyTheme(context, choice);
    }
    // Remembered after applying, so the screen changes under the user's finger. A failed write
    // costs the choice at the next launch, which is worth less than a tap that appears to do
    // nothing -- but it is not silent.
    ConfigManager.getInstance().saveThemeChoice(choice).catch((e: Object) => {
      AppLog.w(TAG, 'could not store the theme choice: %{public}s', messageOf(e));
    });
  }

  /** 深色模式, with its current value. */
  @Builder
  private themeRow() {
    this.infoRow($r('app.string.settings_theme'), this.themeLabel(),
      () => { this.openPicker(SHEET_THEME); })
  }

  /** 默认画质, with the quality a new session starts at. */
  @Builder
  private qualityRow() {
    this.infoRow($r('app.string.settings_quality'), this.qualityLabel(),
      () => { this.openPicker(SHEET_QUALITY); })
  }

  /** 指针模式, with the mode a new session starts in. */
  @Builder
  private defaultPointerRow() {
    this.infoRow($r('app.string.settings_default_pointer'), this.defaultPointerLabel(),
      () => { this.openPicker(SHEET_DEFAULT_POINTER); })
  }

  /** 适配方式, with the fit a new session starts with. */
  @Builder
  private defaultDisplayRow() {
    this.infoRow($r('app.string.settings_default_display'), this.defaultDisplayLabel(),
      () => { this.openPicker(SHEET_DEFAULT_DISPLAY); })
  }

  /**
   * Write the diagnostics to a file the user chooses.
   *
   * The system save dialog, not a private directory: a report the user cannot attach is not an export.
   */
  private exportDiagnostics(): void {
    try {
      this.diagnosticsText = buildDiagnosticReport().text;
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const report = buildDiagnosticReport();
      saveDiagnosticReport(context, report).then((name: string) => {
        if (name.length === 0) {
          return;   // The user cancelled the save dialog; nothing happened, so nothing to say.
        }
        promptAction.showToast({ message: $r('app.string.settings_export_logs_done') });
      }).catch((e: Object) => {
        AppLog.w(TAG, 'could not export the diagnostics: %{public}s', messageOf(e));
        promptAction.showToast({ message: $r('app.string.settings_export_logs_failed') });
      });
    } catch (e) {
      AppLog.w(TAG, 'diagnostics unavailable: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.settings_export_logs_failed') });
    }
  }

  /** The same report, into the clipboard, for pasting into a chat. */
  private copyDiagnostics(): void {
    try {
      const report = buildDiagnosticReport();
      ClipboardBridge.getInstance().setText(report.text).then((ok: boolean) => {
        promptAction.showToast({
          message: ok
            ? $r('app.string.settings_copy_diagnostics_done')
            : $r('app.string.home_copy_id_failed')
        });
      }).catch((e: Object) => {
        AppLog.w(TAG, 'could not copy the diagnostics: %{public}s', messageOf(e));
        promptAction.showToast({ message: $r('app.string.home_copy_id_failed') });
      });
    } catch (e) {
      AppLog.w(TAG, 'diagnostics unavailable: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.home_copy_id_failed') });
    }
  }

  /**
   * AppGallery's write-review page for this app.
   *
   * The system has no in-app review API in this SDK, so this is the documented Deep Linking route:
   * an implicit want whose uri names the bundle and asks the store to open the comment page. It
   * needs AppGallery installed and the app published there; when neither is true the store cannot
   * answer, and the toast says so rather than leaving a row that appears to do nothing.
   */
  private openStoreReview(): void {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const bundle = context.applicationInfo?.name ?? 'com.wenbin.rdremote';
      const want: Want = {
        action: 'ohos.want.action.appdetail',
        uri: 'store://appgallery.huawei.com/app/detail?id=' + bundle + '&action=write-review'
      };
      context.startAbility(want).catch((e: Object) => {
        AppLog.w(TAG, 'could not open the store review page: %{public}s', messageOf(e));
        promptAction.showToast({ message: $r('app.string.settings_store_review_failed') });
      });
    } catch (e) {
      AppLog.w(TAG, 'no ability context for the store: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.settings_store_review_failed') });
    }
  }

  /**
   * The statement's address, or what the service says about it.
   *
   * With AppGallery's hosted statement the app holds no copy of the text: the value shown is the
   * store's own URL, or the consent state when there is no URL to show yet (a development build, or
   * the emulator, where the service is not supported).
   */
  private privacyPolicyValue(): ResourceStr {
    const url = privacyStatementUrl();
    if (url.length > 0) {
      return url;
    }
    return privacyAvailable() ? privacyStateLabel(privacyState())
      : $r('app.string.privacy_state_unavailable');
  }

  private userAgreementValue(): ResourceStr {
    const url = userAgreementUrl();
    return url.length > 0 ? url : $r('app.string.privacy_state_unavailable');
  }

  private openPrivacyStatement(): void {
    this.openPrivacyLink(privacyStatementUrl());
  }

  private openUserAgreement(): void {
    this.openPrivacyLink(userAgreementUrl());
  }

  /** One way to open either link, so the failure message is written once. */
  private openPrivacyLink(url: string): void {
    if (url.length === 0) {
      promptAction.showToast({ message: $r('app.string.privacy_state_unavailable') });
      return;
    }
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      context.openLink(url).catch((e: Object) => {
        AppLog.w(TAG, 'could not open the privacy link: %{public}s', messageOf(e));
        promptAction.showToast({ message: $r('app.string.privacy_open_failed') });
      });
    } catch (e) {
      AppLog.w(TAG, 'no ability context for the privacy link: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.privacy_open_failed') });
    }
  }

  /** Open the project's issue tracker in the browser. */
  private openIssueTracker(): void {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      context.openLink(ISSUE_TRACKER_URL).catch((e: Object) => {
        AppLog.w(TAG, 'could not open the issue tracker: %{public}s', messageOf(e));
        promptAction.showToast({ message: $r('app.string.settings_report_issue_failed') });
      });
    } catch (e) {
      AppLog.w(TAG, 'no ability context for the issue tracker: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.settings_report_issue_failed') });
    }
  }

  /** The heading above a card, in the system's own heading size and colour. */
  @Builder
  private sectionHeader(title: ResourceStr) {
    Text(title)
      .fontSize($r('app.float.font_caption'))
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      // A little more room above than below, so the heading reads as the title of the card under it
      // rather than as a row floating between two of them.
      .padding({ top: $r('app.float.space_sm'), bottom: $r('app.float.space_xs') })
  }

  /**
   * The hairline between two rows of one card.
   *
   * Inset by the group's own 4vp card padding plus 12vp, which is the 16vp every other card in this
   * app sets its text to -- so the divider starts where the label does.
   */
  private rowDivider(): ListDividerOptions {
    return {
      strokeWidth: 0.5,
      color: $r('app.color.divider'),
      startMargin: $r('app.float.space_md'),
      endMargin: $r('app.float.space_md')
    };
  }

  /**
   * One settings row: a label, a value, and an arrow when there is somewhere to go.
   *
   * The arrow is what says a row leads somewhere, and it is the platform's own chevron rather than
   * a character. A row with no action has none, so a value that cannot be changed does not invite a
   * tap that does nothing.
   */
  /** Put this device's id on the clipboard, and say so. */
  private copyLocalId(): void {
    if (this.myId.length === 0) {
      return;
    }
    ClipboardBridge.getInstance().setText(this.myId).then((ok: boolean) => {
      promptAction.showToast({
        message: ok ? $r('app.string.home_copy_id_done') : $r('app.string.home_copy_id_failed')
      });
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not copy the device id: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.home_copy_id_failed') });
    });
  }

  @Builder
  private infoRow(label: ResourceStr, value: ResourceStr, action?: () => void) {
    Row({ space: $r('app.float.space_md') }) {
      Text(label)
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.text_title'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        // The label sizes to what it says rather than to half the row: "系统架构" does not need half
        // of the width, and holding half of it is what cut the value beside it off. The cap is the
        // guarantee that the value keeps at least half.
        .constraintSize({ maxWidth: '50%' })
        .textAlign(TextAlign.Start)

      Text(value)
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1)
        .textAlign(TextAlign.End)

      if (action !== undefined) {
        SymbolGlyph($r('sys.symbol.chevron_right'))
          .fontSize($r('app.float.font_body'))
          .fontColor([$r('app.color.text_secondary')])
      }
    }
    .width('100%')
    .height($r('app.float.row_height'))
    .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
    // Read as one statement rather than as two unrelated lines.
    .accessibilityGroup(true)
    .onClick(() => {
      if (action !== undefined) {
        action();
      }
    })
  }

  /**
   * One settings row whose value is a switch.
   *
   * Built like {@link infoRow} -- same height, padding, divider alignment and press surface -- so a
   * toggle section does not read as a different kind of list. The label sits over its explanation
   * because a switch that changes what happens to the user's clipboard needs to say what it does,
   * and there is nowhere else on the row for that.
   */
  @Builder
  private switchRow(label: ResourceStr, on: boolean, hint: ResourceStr,
                    onToggle: (value: boolean) => void) {
    Row({ space: $r('app.float.space_md') }) {
      Column({ space: $r('app.float.space_xxs') }) {
        Text(label)
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.text_title'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(hint)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: on })
        .onChange((isOn: boolean) => {
          onToggle(isOn);
        })
        // The row's own tap does nothing: a switch inside a tappable row makes the whole card
        // flip it, and brushing the card while scrolling would change a setting. The label is
        // read out by the Text above it, which the row already groups with this switch.
        .accessibilityLevel('no')
    }
    .width('100%')
    .height($r('app.float.row_height'))
    .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
    .accessibilityGroup(true)
  }

  /**
   * Write a preference and report what the core now holds.
   *
   * Written first and read back, rather than trusting the switch: the core is what a session reads,
   * and a write that failed would otherwise leave a switch showing something that is not in force.
   */
  private setPreference(key: string, on: boolean, apply: (stored: boolean) => void): void {
    try {
      setUserDefaultOption(key, optionValue(on));
      const stored = isOptionOn(getUserDefaultOption(key));
      apply(stored);
      if (stored === on) {
        promptAction.showToast({ message: $r('app.string.settings_saved') });
      } else {
        promptAction.showToast({ message: $r('app.string.settings_save_failed') });
      }
    } catch (e) {
      AppLog.w(TAG, 'could not write %{public}s: %{public}s', key, messageOf(e));
      promptAction.showToast({ message: $r('app.string.settings_save_failed') });
    }
  }

  /**
   * The signed-in account.
   *
   * A row that says a name and an email is not enough for the one place in the app that shows who
   * is signed in: the avatar the server already sends was fetched at login and then never drawn,
   * and the display name and admin flag were not even read. This draws what the account actually
   * has -- picture, the name the user chose, the login name when they differ, the email, and
   * whether the account administers its server -- and keeps the whole card as the sign-out target,
   * because there is nowhere else to sign out from.
   */
  @Builder
  private buildAccountCard() {
    Row({ space: $r('app.float.space_md') }) {
      this.buildAvatar()

      Column({ space: $r('app.float.space_xxs') }) {
        Row({ space: $r('app.float.space_xs') }) {
          Text(this.accountTitle())
            .fontSize($r('app.float.font_body'))
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.text_title'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1)
          if (this.userProfile.isAdmin) {
            // A small mark rather than a row of its own: it qualifies the name beside it.
            Text($r('app.string.settings_account_admin'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.brand_text'))
              .backgroundColor($r('app.color.status_online_bg'))
              .borderRadius($r('app.float.radius_control'))
              .padding({
                left: $r('app.float.space_xs'), right: $r('app.float.space_xs'),
                top: 1, bottom: 1
              })
              .flexShrink(0)
          }
        }
        .width('100%')

        // The login name, only when the display name is what is shown above: when they are the
        // same it would be the same string twice.
        if (this.accountSubtitle().length > 0) {
          Text(this.accountSubtitle())
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.chevron_right'))
        .fontSize($r('app.float.font_body'))
        .fontColor([$r('app.color.text_secondary')])
    }
    .width('100%')
    .padding({
      left: $r('app.float.space_md'), right: $r('app.float.space_md'),
      top: $r('app.float.space_md'), bottom: $r('app.float.space_md')
    })
    .accessibilityGroup(true)
    .onClick(() => {
      this.confirmLogout();
    })
  }

  /**
   * The account's picture, or its initial.
   *
   * The server sends either a data URI or a plain URL, and the desktop client draws both. An
   * account with neither -- which is most of them -- gets the first character of its name on the
   * brand colour, so the row is not a blank circle and still reads as "this account".
   */
  @Builder
  private buildAvatar() {
    if (this.avatarSource().length > 0) {
      Image(this.avatarSource())
        .width($r('app.float.touch_target_min'))
        .height($r('app.float.touch_target_min'))
        .borderRadius(22)
        .objectFit(ImageFit.Cover)
        .flexShrink(0)
        // The name beside it already identifies the account.
        .accessibilityLevel('no')
    } else {
      Text(this.initialOf(this.accountTitle()))
        .width($r('app.float.touch_target_min'))
        .height($r('app.float.touch_target_min'))
        .borderRadius(22)
        .backgroundColor($r('app.color.brand'))
        .fontColor($r('app.color.on_brand'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Medium)
        .textAlign(TextAlign.Center)
        .flexShrink(0)
        .accessibilityLevel('no')
    }
  }

  /** What to call the account: the display name when there is one, else the login name. */
  private accountTitle(): string {
    const display = this.userProfile.displayName.trim();
    return display.length > 0 ? display : this.userProfile.username;
  }

  /** The line under the name: the login name when it is not already the title, else the email. */
  private accountSubtitle(): string {
    const title = this.accountTitle();
    const login = this.userProfile.username.trim();
    if (login.length > 0 && login !== title) {
      return login;
    }
    return this.userProfile.email.trim();
  }

  /**
   * The avatar as something Image can load, or an empty string.
   *
   * A `data:` URI is passed through as it is; anything that is not a URL is dropped rather than
   * handed to Image, which would raise on it. The server's field is free-form, so this is not
   * defensive typing -- it is the difference between a picture and a broken image.
   */
  private avatarSource(): string {
    const raw = this.userProfile.avatar.trim();
    if (raw.startsWith('data:image/') || raw.startsWith('http://') || raw.startsWith('https://')) {
      return raw;
    }
    return '';
  }

  /** The first character of a name, for the fallback avatar. */
  private initialOf(name: string): string {
    const trimmed = name.trim();
    return trimmed.length > 0 ? trimmed.substring(0, 1).toUpperCase() : '?';
  }

  /** Ask before signing out; the card itself is the target. */
  /**
   * The CPU architecture this build is running on, in the name people expect.
   *
   * `deviceInfo.abiList` is the system's own answer and covers the arm64 phone and the x86_64
   * emulator alike; the short names are just what fits on a settings row.
   */
  private archName(): string {
    try {
      const abi = deviceInfo.abiList;
      if (abi.indexOf('arm64') >= 0) {
        return 'AArch64';
      }
      if (abi.indexOf('x86_64') >= 0) {
        return 'x86_64';
      }
      if (abi.indexOf('arm') >= 0) {
        return 'ARM';
      }
      return abi.length > 0 ? abi : '—';
    } catch (e) {
      return '—';
    }
  }

  private confirmLogout(): void {
    AlertDialog.show({
      title: $r('app.string.settings_logout'),
      message: $r('app.string.settings_logout_confirm'),
      primaryButton: {
        value: $r('app.string.common_cancel'),
        action: () => {}
      },
      secondaryButton: {
        value: $r('app.string.settings_logout'),
        fontColor: $r('app.color.danger'),
        action: () => {
          this.onLogout();
        }
      },
      cancel: () => {}
    });
  }

  @Builder
  private accountRow() {
    if (this.userProfile.isLoggedIn) {
      this.buildAccountCard()
    } else {
      this.infoRow($r('app.string.settings_account_none'),
        $r('app.string.settings_account_hint'),
        () => {
          this.onLogin();
        })
    }
  }
}

/** One quality choice, as the picker lists it. */
interface QualityOption {
  /** The core's own name for it, which is what gets written. */
  value: string;
  label: ResourceStr;
  hint: ResourceStr;
}

/** One theme choice, as the picker lists it. */
interface ThemeOption {
  value: number;
  label: ResourceStr;
}
