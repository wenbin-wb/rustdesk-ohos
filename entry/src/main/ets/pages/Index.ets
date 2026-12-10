/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * Application shell.
 *
 * Adapts to the window rather than to a device category: the system `Tabs` component
 * carries the navigation in both layouts, switching its bar to the side once the window is
 * wide enough for a two-column arrangement. That covers phone portrait, phone landscape,
 * an unfolded foldable, a tablet and a 2in1 from one component -- there is no per-device
 * branch and no hand-drawn tab bar.
 *
 * See common/Breakpoint.ets for the thresholds and why they are width-based.
 */

import { AppLog } from '../common/AppLog';
import {
  HdsTabs, HdsTabsController, hdsMaterial, HdsListItemCard,
  HdsNavigation, HdsNavigationTitleMode, HdsNavigationMenuItemOptions,
  HdsNavigationTitleBarStyle, HideMode, ScrollEffectType, SystemMaterialParams,
  TextSymbolGlyphOptions
} from '@kit.UIDesignKit';
import { curves, CustomContentDialog, SymbolGlyphModifier } from '@kit.ArkUI';
import { WindowInsets, windowInsets } from '../common/WindowInsets';
import {
  Breakpoint, observeBreakpoint, usesSideNavigation, pagePadding, maxContentWidth, sideRailWidth
} from '../common/Breakpoint';
import { RemoteTab } from '../components/RemoteTab';
import { idKey, isConnectableId } from '../common/PeerId';
import { AddressBookTab, ADDRESS_BOOK_SEARCH_KEY } from '../components/AddressBookTab';
import { SettingsTab } from '../components/SettingsTab';
import { invalidServerField, ServerField } from '../common/ServerConfigRules';
import { RemoteSessionPage } from './RemoteSessionPage';
import { FileTransferPage } from './FileTransferPage';
import { ConfigManager, ServerConfig, StoredPeer, UserProfile, emptyProfile } from '../platform/ConfigStorage';
import { getOption, getMyId } from '../platform/RustDeskBridge';
import { logout as accountLogout, isSignedIn, syncAddressBook, refreshCurrentUser,
  login as accountLogin, LoginStep, testApiServer } from '../platform/AccountService';
import { bookDisplayName } from '../common/BookNames';
import { messageOf } from '../common/errors';

const DOMAIN = 0x0000;

/**
 * How long a full-screen page takes to come in or go out.
 *
 * The figure the system's own page transitions run at. Both halves use it, so a page leaving looks
 * like a page arriving rather than like a dismissal.
 */
const PAGE_TRANSITION_MS = 300;
const TAG = 'RustDesk';

/**
 * How much room the content leaves for the large title, in vp.
 *
 * Measured on device rather than derived: with 124vp the settings page's first row landed at y=595
 * and the address book's at y=609, both above the title bar's own bottom edge at y=616 -- so the
 * large title still overlapped them by 2 to 6vp. 136vp clears the tightest of the three pages by
 * about 6vp, and the extra reads as breathing room under a large title rather than as a gap.
 *
 * It is applied INSIDE the scrolling content, not by holding the content below the bar, so the
 * content still scrolls underneath it -- which is what the bar's transparency and its scroll blur
 * exist to show.
 */
const CONTENT_TOP_INSET = 136;

/**
 * The height of the bottom tab bar, in vp.
 *
 * A row of icon-and-label tabs. Only used in the horizontal layout: in the vertical one the bar
 * is the whole side rail and sizes itself.
 */
const TAB_BAR_HEIGHT = 65;

/**
 * Glyph size of a tab icon, in vp.
 *
 * Sized with the breakpoint because the bar it sits in is: a phone's bottom bar is one row, while a
 * tablet's rail is 96-128vp wide -- and a 24vp glyph inside a 128vp rail reads as a mistake rather
 * than as restraint. One step per band, not a continuous scale: the icon must keep its optical
 * weight against the label size, which does not grow continuously either.
 */
const TAB_ICON_SIZE_SM = 24;
const TAB_ICON_SIZE_MD = 26;
const TAB_ICON_SIZE_LG = 30;
const TAB_ICON_SIZE_XL = 32;

/** The bottom bar spans the window; -1 asks the component for its own default. */
const TAB_BAR_WIDTH = -1;

function tabIconSize(breakpoint: Breakpoint): number {
  switch (breakpoint) {
    case Breakpoint.Sm:
      return TAB_ICON_SIZE_SM;
    case Breakpoint.Md:
      return TAB_ICON_SIZE_MD;
    case Breakpoint.Lg:
      return TAB_ICON_SIZE_LG;
    default:
      return TAB_ICON_SIZE_XL;
  }
}

/** Stands in for "no maximum": constraintSize takes a length, not an absence. */
const NO_CONSTRAINT = 100000;

/**
 * What to pass for the bar height when the component should decide.
 *
 * The height attribute takes a Length, not an optional, so "leave it unset" has to be said as a
 * value. The documented contract is that anything below 0 makes the component use its own
 * default -- and for a vertical bar that default is the full height of the Tabs, which is exactly
 * what the side rail wants.
 */
const BAR_HEIGHT_DEFAULT = -1;

/** Height of the search field's row in the title bar, in vp. The bar needs it to lay itself out. */


/**
 * The same room on the address book page, which carries the extra search row.
 *
 * The title bar is taller wherever the bottom builder is present, so the page under it has to leave
 * correspondingly more. Using the plain inset here would put the tag row back under the bar, which
 * is the defect the inset exists to prevent.
 */


/** The shell sheet is showing the overflow menu. */
const SHEET_MORE = 'more';
/** The shell sheet is showing the book chooser. */
const SHEET_BOOK = 'book';

/**
 * Which page a password answer is for.
 *
 * The transfer and the session share one password dialog -- the core authorises both the same
 * way -- so the answer has to say which one asked. Before this it did not, and the first file
 * transfer that needed a password opened a desktop session instead.
 */
const ACTION_SESSION = 'session';
const ACTION_FILE_TRANSFER = 'transfer';

/** One of the lists the address book page can show. */
interface ViewChoice {
  index: number;
  label: ResourceStr;
  hint: ResourceStr;
}

@Entry
@ComponentV2
struct Index {
  @Local private breakpoint: Breakpoint = Breakpoint.Sm;
  /**
   * The server shown under the page title; empty means the built-in public servers.
   *
   * A plain string rather than a ResourceStr: the empty case is what makes the resource fallback
   * unambiguous, and a union-typed state is a poor thing to compare against.
   */
  @Local private serverLabelText: string = '';
  /**
   * Bumped when the title's subtitle changes.
   *
   * HdsNavigation.titleBar takes a plain options object, which ArkUI applies when the container is
   * created and never re-evaluates -- so a subtitle computed from state went stale the moment the
   * user saved new server settings, and only a restart (which rebuilt the container) showed it.
   * Changing this key rebuilds the shell, and with it the title.
   */
  @Local private titleBarEpoch: number = 0;
  @Local private userProfile: UserProfile = emptyProfile();
  /**
   * Bumped whenever the stored peer list changes.
   *
   * The tabs load their lists in aboutToAppear, which runs once: Tabs keeps a TabContent alive
   * after it has been shown, so returning to a tab does not rebuild it. Connecting to a new
   * peer therefore left both lists showing their contents as of first build. The tabs watch
   * this value and reload when it changes.
   */
  @Local private peersRevision: number = 0;

  /**
   * Bumped when the server configuration changes.
   *
   * The settings tab reads the API server and the two switches from the core once, in
   * aboutToAppear, and a TabContent never runs that again. So after the server dialog saved, the
   * tab's own rows still described the previous configuration -- including the API server it
   * shows and the "server" row that names the relay network.
   */
  @Local private serverRevision: number = 0;

  /**
   * Bumped once a connection attempt is over, so the home page can stop saying it is under way.
   *
   * The status line under the connect button is written when the attempt starts, and the only
   * other place that could clear it is the page that knows how the attempt ended. So this counter
   * is that signal: a session that closed, however it ended, means "not connecting any more".
   */
  @Local private attemptRevision: number = 0;

  @Local private isInRemoteSession: boolean = false;
  /**
   * Whether the file transfer is open.
   *
   * Separate from a remote session rather than a mode of one: the core opens a second connection
   * for it, with its own id, so the two can be open on the same peer without sharing anything.
   */
  @Local private isInFileTransfer: boolean = false;
  @Local private connectedTargetId: string = '';

  /** Which tab is showing, so the title bar can name the page it is over. */
  @Local private currentTab: number = 0;

  /**
   * The address books, and which one the address book tab is showing.
   *
   * Held here rather than in that tab because the title bar shows the current book's name and
   * carries the chooser for it. -1 means all books together.
   */
  @Local private bookNames: string[] = [];
  @Local private selectedBook: number = -1;
  /** Which of the address book's three lists is showing. */
  @Local private selectedView: number = 0;
  /**
   * The shell's sheet: which one is up, if any.
   *
   * One sheet with a kind rather than one flag each. Two bindSheet calls on the same component
   * cannot both work -- the second is the one that gets bound -- so the overflow menu silently
   * stopped opening the book chooser when the two were separate. Measured on device: tapping the
   * switcher did nothing and the page was unchanged.
   */
  @Local private sheetOpen: boolean = false;
  @Local private sheetKind: string = SHEET_MORE;

  /**
   * Server configuration, owned here and linked into the settings dialog.
   *
   * The dialog used to read this itself on aboutToAppear, which ran once -- when the page was
   * built, before the core and preferences were ready -- so reopening it showed empty fields
   * even after a successful save. Owning it here and refreshing before each open makes what
   * the dialog shows the same thing the app actually uses.
   */
  @Local private serverCfg: ServerConfig = {
    idServer: '',
    relayServer: '',
    apiServer: '',
    key: '',
    webClientUrl: ''
  };

  /** Detaches the breakpoint listeners; leaving them attached would keep this page alive. */
  private stopObservingBreakpoint: () => void = () => {};

  private tabsController: HdsTabsController = new HdsTabsController();

  /**
   * The scroller the title bar watches.
   *
   * The large title collapses only if something tells it how far the content has moved, and this is
   * that something: it is handed to the shell's Scroll and then bound to the title bar. Without the
   * binding the title stays large and the collapsing never happens.
   */
  private shellScroller: Scroller = new Scroller();
  /**
   * The settings tab's own scroller.
   *
   * Its page is a Scroll of its own rather than a child of the shell's, and the title bar's scroll
   * effect only knows about the scrollers it is told about. Left out, the settings page scrolled
   * under a title bar that never engaged its blur -- a flat slab over moving content, while the
   * other two tabs blurred as they should.
   */
  private settingsScroller: Scroller = new Scroller();

  /**
   * The address book's own list scroller.
   *
   * The title bar hides itself according to how far its content has moved, so it has to be bound to
   * whichever list is on screen -- and the address book brings its own List rather than using the
   * shell's Scroll. Both are bound below; the bar follows whichever one is being scrolled.
   */
  private bookScroller: Scroller = new Scroller();

  /**
   * The remote tab's own list scroller.
   *
   * Same reason as the address book's: that tab now brings a List, and the title bar's collapse is
   * driven by whichever scroller it is told about. Left out, the large title stayed full size while
   * the list moved under it -- the title then overlapped the first card.
   */
  private remoteScroller: Scroller = new Scroller();

  /** The address book's search text, held here because the field lives in the title bar. */
  @Local private searchQuery: string = '';

  /**
   * The immersive material the system draws under the title bar and the tab bar.
   *
   * ADAPTIVE for both, because the guides say so and because this app draws no video into either:
   * the fixed, heavier levels are for small areas on devices with budget to spare, and getting that
   * choice wrong costs heat for no visible gain.
   */
  /**
   * The title bar's colours before the content has scrolled.
   *
   * Both states are spelled out rather than left to the component's defaults, and that is a fix,
   * not a preference. Left unset, the scrolled state keeps the component's own colour, which is
   * white -- fine over the material it was designed for, unreadable over this app's light page,
   * where the large title turned white on white once the list reached the bottom. Naming the theme
   * tokens means both states follow the light and dark resources.
   *
   * The background is transparent at rest so the title sits on the page rather than on a slab of
   * its own; the blurred background arrives with the scroll effect.
   */
  private titleBarOriginalStyle(): HdsNavigationTitleBarStyle {
    return {
      backgroundStyle: { backgroundColor: Color.Transparent },
      contentStyle: {
        titleStyle: {
          mainTitleColor: $r('app.color.text_title'),
          subTitleColor: $r('app.color.text_secondary')
        },
        menuStyle: { iconColor: $r('app.color.text_title') },
        subIconStyle: { iconColor: $r('app.color.text_title') }
      }
    };
  }

  /** The title bar's colours once the scroll effect has taken over. See above for why. */
  private titleBarScrolledStyle(): HdsNavigationTitleBarStyle {
    return {
      contentStyle: {
        titleStyle: {
          mainTitleColor: $r('app.color.text_title'),
          subTitleColor: $r('app.color.text_secondary')
        },
        menuStyle: { iconColor: $r('app.color.text_title') },
        subIconStyle: { iconColor: $r('app.color.text_title') }
      }
    };
  }

  private shellMaterial(): SystemMaterialParams {
    return {
      // ADAPTIVE rather than IMMERSIVE for the type, and ADAPTIVE for the level: the system then
      // picks the material that suits the hardware rather than the heaviest one it can name. On a
      // device that supports light sense that choice is the immersive material; on one that does
      // not it degrades instead of costing a frame.
      materialType: hdsMaterial.MaterialType.ADAPTIVE,
      materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE
    };
  }

  // The window's avoid areas, in px, from the shared V2 store EntryAbility publishes into. The
  // window is laid out full screen, so the framework does not inset content on its own and these
  // have to be applied here. Measured on device: without them the tab bar sat on the last pixel row.
  @Local private insets: WindowInsets = windowInsets();

  // --- dialogs ---------------------------------------------------------------------------------
  //
  // All three are CustomContentDialog itself, which is how the component is documented: it is
  // declared `@CustomDialog` in the SDK (@ohos.arkui.advanced.Dialog.d.ets), so it belongs in the
  // controller's `builder` rather than inside another @CustomDialog struct.
  //
  // This batch shipped them the other way round -- one @CustomDialog struct per dialog, with
  // CustomContentDialog nested inside its build() -- and that cannot work. The outer struct becomes
  // the dialog's content, so the nested CustomContentDialog is only a child component and the
  // framework never builds the dialog container around it. On the emulator the visible result was a
  // dialog with no card: title, fields and buttons drew straight over the page, and a tap anywhere
  // below the fields fell through to the mask and closed the dialog -- so 测试连接 / 保存 / 重置 could
  // not be pressed at all. `customStyle: true`, which all four controllers carried, is the same
  // mistake seen from the other side: it suppresses the framework's own container on the assumption
  // that the builder draws one.
  //
  // The price of the documented shape is that the page owns the state. `buttons` is a plain array
  // captured when the controller is built, so a label cannot follow a flag the way the old
  // per-dialog structs let it (the old login button read "正在登录…" from its own @State). Progress
  // is therefore reported in the content area, which is also where the user is looking.

  private serverSettingsDialogController: CustomDialogController = new CustomDialogController({
    builder: CustomContentDialog({
      primaryTitle: $r('app.string.dialog_server_title'),
      secondaryTitle: $r('app.string.dialog_server_hint'),
      contentBuilder: () => {
        this.buildServerSettingsContent();
      },
      buttons: [
        {
          value: $r('app.string.dialog_server_reset'),
          action: () => {
            this.resetServerFields();
          }
        },
        {
          value: $r('app.string.dialog_server_save'),
          buttonStyle: ButtonStyleMode.EMPHASIZED,
          action: () => {
            this.saveServerConfig();
          }
        }
      ]
    }),
    alignment: DialogAlignment.Center,
    autoCancel: true,
    maskColor: $r('app.color.mask')
  });

  /**
   * Why the last save failed.
   *
   * Kept apart from the test result below on purpose: they answer different questions and can both
   * be true at once.
   */
  @Local private serverStatusMsg: ResourceStr = '';
  /** Whether there is anything to show: a resource has no emptiness of its own. */
  @Local private serverHasStatus: boolean = false;
  /**
   * Whether a save is in flight.
   *
   * The write is a preferences flush behind an await. A second tap while it was in flight wrote the
   * configuration twice and ran the saved-callback twice, which rebuilt the page under the dialog.
   */
  @Local private serverSaving: boolean = false;
  /**
   * Whether a reachability test is in flight.
   *
   * Separate from `serverSaving` because the two are different actions with different outcomes: a
   * test leaves the dialog open either way, and a save closes it on success.
   */
  @Local private serverTesting: boolean = false;
  /** The last test's outcome, and whether there is one -- the line is coloured by that. */
  @Local private serverTestOk: boolean = false;
  @Local private serverHasTest: boolean = false;
  /** The test's own message, kept apart from `serverStatusMsg`; see above. */
  @Local private serverTestMsg: ResourceStr = '';

  private loginDialogController: CustomDialogController = new CustomDialogController({
    builder: CustomContentDialog({
      primaryTitle: $r('app.string.dialog_login_title'),
      secondaryTitle: $r('app.string.dialog_login_hint'),
      contentBuilder: () => {
        this.buildLoginContent();
      },
      buttons: [
        {
          value: $r('app.string.common_cancel'),
          action: () => {
            this.loginDialogController.close();
          }
        }
        // Submitting is a Button in the content, not one of these.
        //
        // A CustomContentDialog button closes the dialog as its action returns, and signing in has
        // two states that only exist after that point: the second factor the server asks for, and
        // the rejection it sends back. With the action here, the code field never appeared and the
        // failure closed the dialog -- an account with 2FA could not sign in at all.
      ]
    }),
    alignment: DialogAlignment.Center,
    autoCancel: true,
    maskColor: $r('app.color.mask')
  });

  /** Cleared per open, so a previous attempt's password is not left on screen. */
  @Local private loginAccount: string = '';
  @Local private loginPassword: string = '';
  @Local private loginLoading: boolean = false;
  /**
   * What went wrong, and whether anything did.
   *
   * The message is a resource where this page wrote it and a plain string where the server did, so
   * the two cannot share a type and emptiness cannot be read off the message. Hence the flag.
   */
  @Local private loginErrorMsg: ResourceStr = '';
  @Local private loginHasError: boolean = false;
  /**
   * The second step, when the server asked for one.
   *
   * Empty kind means the dialog is still asking for the password. Once set, the password fields give
   * way to a code field: repeating them would invite the user to retype a password that has already
   * been accepted, and the server would then treat the call as a fresh first step.
   */
  @Local private loginStepKind: string = '';
  @Local private loginStepCode: string = '';
  /** The secret that ties the code to the half-finished login. */
  private loginStepSecret: string = '';

  // Target of the password dialog. The dialog needs it at open time, so it is state on the
  // page rather than a constructor argument.
  @Local private passwordTargetId: string = '';

  /** The field, the remember box and the error line; all reset on open. */
  @Local private passwordInputValue: string = '';
  @Local private passwordRememberValue: boolean = true;
  @Local private passwordErrorMessage: ResourceStr = '';
  @Local private passwordHasError: boolean = false;

  /**
   * The password to authorise the session with.
   *
   * Set from the dialog, or from the store when the peer has a remembered one. Held here because
   * the session page is built from this page's state and the core needs the value at that point.
   */
  @Local private sessionPassword: string = '';

  /**
   * Whether the user asked for that password to be remembered.
   *
   * Carried to the page rather than acted on here: the password has not been accepted by the peer
   * yet, and storing it before it has means a typo becomes the remembered password. The session
   * stores it on the first frame, which is the first evidence it works.
   */
  @Local private sessionPasswordRemember: boolean = true;

  /**
   * What the password dialog is being answered for.
   *
   * A transfer and a session share the password step, and the dialog does not know which one asked.
   * Without this, the first transfer that needed a password came back into a desktop session.
   */
  @Local private pendingAction: string = ACTION_SESSION;

  /**
   * Held as a member, not as a local.
   *
   * This dialog used to be built into a local `const controller` inside the open method. The
   * dialog opened, but its close control was never bound, so the first call to close it -- on
   * tapping connect -- threw "Cannot read property close of undefined" and took the app down. The
   * framework binds the controller through this declaration, so the reference has to outlive the
   * open call.
   */
  private passwordDialogController: CustomDialogController = new CustomDialogController({
    builder: CustomContentDialog({
      primaryTitle: $r('app.string.dialog_password_title'),
      secondaryTitle: $r('app.string.dialog_password_hint'),
      contentBuilder: () => {
        this.buildPasswordContent();
      },
      buttons: [
        {
          value: $r('app.string.common_cancel'),
          action: () => {
            this.dismissPasswordDialog();
          }
        },
        {
          value: $r('app.string.devices_connect'),
          buttonStyle: ButtonStyleMode.EMPHASIZED,
          action: () => {
            this.submitPassword();
          }
        }
      ]
    }),
    alignment: DialogAlignment.Center,
    autoCancel: true,
    maskColor: $r('app.color.mask'),
    // A tap outside the dialog, or the Back button, is the third way to close it without
    // answering. autoCancel allows the tap; once this callback is registered the framework stops
    // dismissing on its own and waits for `dismiss()` to be called -- see the SDK note on
    // onWillDismiss. Not calling it would leave the tap doing nothing at all, which is worse than
    // the bug this is fixing, so it is called explicitly.
    onWillDismiss: (action: DismissDialogAction) => {
      this.handlePasswordDismissed();
      action.dismiss();
    }
  });

  aboutToAppear(): void {
    this.stopObservingBreakpoint = observeBreakpoint(this.getUIContext(), (bp: Breakpoint) => {
      this.breakpoint = bp;
    });
    // Both of these reach the native module, so neither may reject unhandled: a rejected
    // promise from aboutToAppear takes the process down, and a module that failed to load is
    // precisely the failure this app has hit before. Every other startup read is guarded the
    // same way.
    this.loadServerConfig().catch((e: Object) => {
      AppLog.w(TAG, 'server config unavailable: %{public}s', messageOf(e));
    });
    this.loadUserProfile().catch((e: Object) => {
      AppLog.w(TAG, 'user profile unavailable: %{public}s', messageOf(e));
    });
    this.refreshAccount().catch((e: Object) => {
      AppLog.w(TAG, 'account refresh failed: %{public}s', messageOf(e));
    });
  }

  /**
   * Re-read the account's address book when a session is already signed in.
   *
   * Only when already signed in: this must never prompt, and it must not sign anyone in. The point
   * is that a book fetched on some earlier run is stale -- devices get added and renamed from other
   * clients -- and the stored copy is what the lists read, so without this the app would show
   * whatever was true the last time the user typed their password. The desktop client refreshes on
   * the same trigger.
   *
   * A failure is logged and otherwise ignored, because the stored book is still usable and a
   * network problem at launch should not produce an error the user has to dismiss.
   */
  private async refreshAccount(): Promise<void> {
    if (!isSignedIn()) {
      return;
    }
    // The account first: its display name, avatar and admin flag are theirs to change from
    // another client, and the settings page is where they are shown.
    try {
      this.userProfile = await refreshCurrentUser();
    } catch (e) {
      AppLog.w(TAG, 'account refresh: %{public}s', messageOf(e));
    }
    const result = await syncAddressBook();
    if (!result.success) {
      AppLog.w(TAG, 'address book refresh: %{public}s', result.message);
      if (result.unauthorized === true) {
        await this.handleExpiredSession();
      }
      return;
    }
    AppLog.i(TAG, 'address book refreshed: %{public}d peers', result.peers);
    // The tabs read the stored book in their own aboutToAppear, which has already run by now, so
    // they are told to read it again.
    this.peersRevision += 1;
  }

  /**
   * The server refused the stored token: sign the app out of that account and say so.
   *
   * Without this the app went on presenting itself as signed in while every request failed, and
   * the user's only clue was "address book sync failed" -- which reads like a network problem and
   * has no action attached to it. A 401 has exactly one action: sign in again.
   *
   * `handleLogout` clears the token and the stored profile, so the settings card goes back to its
   * signed-out state and the next sign-in starts clean.
   */
  private async handleExpiredSession(): Promise<void> {
    if (!isSignedIn()) {
      // Already dealt with by an earlier call in this session.
      return;
    }
    AppLog.i(TAG, 'the stored token was refused; signing out');
    await this.handleLogout();
    try {
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.account_session_expired')
      });
    } catch (e) {
      // A toast that cannot be shown must not undo the sign-out.
      AppLog.w(TAG, 'could not report the expired session: %{public}s', messageOf(e));
    }
  }

  aboutToDisappear(): void {
    this.stopObservingBreakpoint();
  }

  /**
   * The system back gesture.
   *
   * A session and a file transfer both fill the window and look like the app itself, so back has to
   * leave *them* rather than the app: without this, back during a session closed the whole
   * application and dropped the connection with nothing said. Everywhere else the default stands
   * (the system leaves the app).
   *
   * Returning true means "handled, do not also leave the app".
   */
  onBackPress(): boolean {
    if (this.isInFileTransfer) {
      this.isInFileTransfer = false;
      return true;
    }
    if (this.isInRemoteSession) {
      this.setSessionOpen(false);
      return true;
    }
    return false;
  }

  private async loadServerConfig(): Promise<void> {
    const config = ConfigManager.getInstance();
    const cfg: ServerConfig = await config.getServerConfig();
    // Keep the full configuration, not just the label: the settings dialog edits these values
    // and shows them when reopened.
    this.serverCfg = cfg;
    // Read the effective values back from the core rather than trusting the local copy, so the
    // label shows the server the app will actually use. An empty result means the core is on its
    // built-in default, i.e. the public servers.
    //
    // Guarded locally rather than left to the caller: this is on the startup path, and if the
    // core is unreachable the label should still fall back to the stored value rather than the
    // function abandoning before it sets anything.
    //
    // Two keys, and the relay one matters. The line under the title names the relay network, but it
    // used to be taken from `custom-rendezvous-server` alone -- so someone who configured only a
    // self-hosted relay kept reading "官方中继网络" and concluded their save had been ignored. It had
    // not; the label was looking at the wrong key.
    const idServer = this.coreOption('custom-rendezvous-server', cfg.idServer);
    const relayServer = this.coreOption('relay-server', cfg.relayServer);
    this.applyServerLabel(idServer, relayServer);
  }

  /**
   * The line under the page title: the ID server, else the relay server, else the public one.
   *
   * A function rather than state so the resource is resolved at the point of display, and so the
   * empty case has one meaning: no custom server.
   */
  private serverLabelValue(): ResourceStr {
    if (this.serverLabelText.length === 0) {
      return $r('app.string.home_public_relay');
    }
    if (!usesSideNavigation(this.breakpoint)) {
      return this.serverLabelText;
    }
    // Beside a rail there is no room for a host:port, and a subtitle is a label rather than a value.
    // The address itself is one tap away, on the server row in Settings.
    return $r('app.string.server_custom_label');
  }

  /**
   * Write the label, and rebuild the title bar when it actually changes.
   *
   * Rebuilding is the only way to refresh it: see titleBarEpoch.
   */
  private applyServerLabel(idServer: string, relayServer: string): void {
    const id = idServer.trim();
    const next = id.length > 0 ? id : relayServer.trim();
    if (next === this.serverLabelText) {
      return;
    }
    this.serverLabelText = next;
    // Rebuilt on the next tick rather than inside this call: this runs from the settings dialog's
    // save handler, just before it closes, and tearing the shell down under a closing dialog is how
    // flicker and lost focus happen.
    setTimeout(() => {
      this.titleBarEpoch += 1;
    }, 0);
  }

  /**
   * One core option, or the stored copy when the core cannot answer.
   *
   * The stored copy is what the settings dialog wrote on the same save, so it is the same value;
   * it exists so a core that is still coming up cannot blank a label that is correct on disk.
   */
  private coreOption(key: string, stored: string): string {
    try {
      const fromCore = getOption(key).trim();
      if (fromCore.length > 0) {
        return fromCore;
      }
    } catch (e) {
      AppLog.w(TAG, 'core option %{public}s unavailable: %{public}s', key,
        messageOf(e));
    }
    return (stored || '').trim();
  }

  /**
   * Show the server settings, with the stored values loaded first.
   *
   * The load is awaited on purpose: opening straight away would show whatever the page last
   * held, and on a cold start that is empty. A failed load must not stop the dialog from
   * opening, or a bad read would make the settings unreachable; the fields would simply open
   * with the values the page already had.
   */
  private async openServerSettings(): Promise<void> {
    try {
      await this.loadServerConfig();
    } catch (e) {
      AppLog.w(TAG, 'could not load the server configuration: %{public}s', messageOf(e));
    }
    // Cleared per open: the previous visit's failure line and test result are about a configuration
    // the user may since have changed.
    this.serverHasStatus = false;
    this.serverHasTest = false;
    this.serverSettingsDialogController.open();
  }

  /** Clear the fields back to "built-in". Save is still what applies it. */
  private resetServerFields(): void {
    this.serverCfg = {
      idServer: '',
      relayServer: '',
      apiServer: '',
      key: '',
      webClientUrl: ''
    };
    this.serverHasStatus = false;
    this.serverHasTest = false;
  }

  /**
   * Try the address in the API field, without saving it.
   *
   * A self-hosted server is the field most likely to be wrong and the hardest to check by reading:
   * a typo in the host, a port that is not forwarded, an http/https mismatch. Saving first and
   * finding out on the next connect turns a typo into "the app does not work".
   *
   * Does nothing without an address: an empty field means the built-in server, which the app is
   * already using, so there is nothing to test.
   */
  private async testServerConnection(): Promise<void> {
    if (this.serverTesting) {
      return;
    }
    const api = this.serverCfg.apiServer.trim();
    if (api.length === 0) {
      return;
    }
    this.serverTesting = true;
    this.serverHasTest = false;
    try {
      const result = await testApiServer(api);
      this.serverTestOk = result.ok;
      this.serverTestMsg = result.message;
      this.serverHasTest = true;
    } catch (e) {
      AppLog.w(TAG, 'server test threw: %{public}s', messageOf(e));
      this.serverTestOk = false;
      this.serverTestMsg = $r('app.string.dialog_server_test_failed');
      this.serverHasTest = true;
    } finally {
      this.serverTesting = false;
    }
  }

  /**
   * Save and close.
   *
   * The failure path reports rather than closing silently. Closing regardless would tell the user
   * the settings were applied when they were not; staying open with no message looks like the button
   * did nothing at all.
   */
  private async saveServerConfig(): Promise<void> {
    if (this.serverSaving) {
      return;
    }
    this.serverSaving = true;
    this.serverHasStatus = false;
    const cfg: ServerConfig = {
      idServer: this.serverCfg.idServer.trim(),
      relayServer: this.serverCfg.relayServer.trim(),
      apiServer: this.serverCfg.apiServer.trim(),
      key: this.serverCfg.key.trim(),
      webClientUrl: (this.serverCfg.webClientUrl || '').trim()
    };
    // Checked before the write, not after the first failed connection: these fields end up as
    // hosts and URLs, and a malformed one is accepted by the store and then fails silently when the
    // core tries to use it. An empty field means "built-in", which is why empty is allowed.
    const problem: Resource | undefined = invalidServerField(cfg);
    if (problem !== undefined) {
      this.serverStatusMsg = problem;
      this.serverHasStatus = true;
      this.serverSaving = false;
      // Said out loud too: the dialog closes on any button press, so a line drawn inside it is gone
      // before it can be read. The toast is the only part of this that survives the close.
      this.getUIContext().getPromptAction().showToast({ message: problem });
      return;
    }
    try {
      await ConfigManager.getInstance().saveServerConfig(cfg);
      // Applied from what was just saved rather than re-read: the value is right here, and a read
      // that lands before the core has taken it left the title saying "official" after a save.
      this.serverCfg = cfg;
      this.applyServerLabel(cfg.idServer, cfg.relayServer);
      // The settings tab's own rows read the core once; see serverRevision.
      this.serverRevision += 1;
      this.loadServerConfig().catch((e: Object) => {
        AppLog.w(TAG, 'could not reload the server configuration: %{public}s', messageOf(e));
      });
      this.serverSettingsDialogController.close();
      // Said out loud: the dialog closes on the save, and the only other trace is the subtitle under
      // the page title -- easy to miss, and easy to read as "the save did nothing".
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.settings_saved')
      });
    } catch (e) {
      AppLog.e(TAG, 'could not save the server configuration: %{public}s', messageOf(e));
      this.serverStatusMsg = $r('app.string.settings_save_failed');
      this.serverHasStatus = true;
      // As above: the dialog is already closing, so the toast is what the user can still see.
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.settings_save_failed')
      });
    } finally {
      // Cleared on every path: a closed dialog keeps the page alive, and a stuck flag would make the
      // next open unable to save.
      this.serverSaving = false;
    }
  }

  /**
   * One labelled input.
   *
   * The field name is passed, not the value, and the value is read from `serverCfg` inside the
   * builder. ArkUI does not refresh a @Builder whose parameters are passed by value, so a builder
   * taking the text would keep showing whatever it was first given -- the fields would ignore both
   * the load and Reset, leaving the dialog showing one configuration while saving another. Reading
   * the state here keeps the two in step. The key is a literal that never changes, so passing it by
   * value is safe.
   */
  @Builder
  private serverField(field: ServerField, label: ResourceStr, placeholder: ResourceStr) {
    Column({ space: $r('app.float.space_xs') }) {
      Text(label)
        .fontSize($r('app.float.font_caption'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      TextInput({ text: this.serverFieldValue(field), placeholder: placeholder })
        .height($r('app.float.field_height'))
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.input_placeholder'))
        .backgroundColor($r('app.color.input_bg'))
        .borderRadius($r('app.float.radius_control'))
        .onChange((v: string) => {
          this.setServerField(field, v);
        })
    }
    .width('100%')
  }

  private serverFieldValue(field: ServerField): string {
    switch (field) {
      case ServerField.Id: return this.serverCfg.idServer;
      case ServerField.Relay: return this.serverCfg.relayServer;
      case ServerField.Api: return this.serverCfg.apiServer;
      default: return this.serverCfg.key;
    }
  }

  /**
   * One field of the server settings, as it is typed.
   *
   * The whole configuration is replaced rather than one of its fields written in place. Under V2 a
   * `@Local` object is watched as a whole value -- writing `this.serverCfg.apiServer = value` does
   * not re-render, and the cleartext warning that depends on the address then appeared and
   * disappeared a frame late (or not at all until something else changed). V1's `@State` watched one
   * level into the object, which is the behaviour this restores.
   */
  private setServerField(field: ServerField, value: string): void {
    const next: ServerConfig = {
      idServer: this.serverCfg.idServer,
      relayServer: this.serverCfg.relayServer,
      apiServer: this.serverCfg.apiServer,
      key: this.serverCfg.key,
      webClientUrl: this.serverCfg.webClientUrl
    };
    switch (field) {
      case ServerField.Id: next.idServer = value; break;
      case ServerField.Relay: next.relayServer = value; break;
      case ServerField.Api: next.apiServer = value; break;
      default: next.key = value; break;
    }
    this.serverCfg = next;
  }

  /**
   * Whether the API address as typed would travel unencrypted.
   *
   * A bare host gets the http scheme when it is used (see AccountService), so it counts as cleartext
   * too. An empty field means the built-in server, which is https and does not warn.
   */
  private serverApiIsCleartext(): boolean {
    const api = this.serverCfg.apiServer.trim();
    if (api.length === 0) {
      return false;
    }
    return !api.startsWith('https://');
  }

  /** The four fields, and the lines that say something about them. */
  @Builder
  private buildServerSettingsContent() {
    Column({ space: $r('app.float.space_md') }) {
      this.serverField(ServerField.Id, $r('app.string.dialog_server_id'), 'custom.rustdesk.com')
      this.serverField(ServerField.Relay, $r('app.string.dialog_server_relay'), 'relay.example.com')
      this.serverField(ServerField.Api, $r('app.string.dialog_server_api'),
        'http://custom.rustdesk.com:21114')
      this.serverField(ServerField.Key, $r('app.string.dialog_server_key'), 'Base64')

      // Said only when it is true, and said rather than changed: a self-hosted server usually speaks
      // plain HTTP, and rewriting the scheme would cut off every deployment without TLS -- but
      // signing in over it sends the password in clear, which is worth a line where the address is
      // entered.
      if (this.serverApiIsCleartext()) {
        Text($r('app.string.dialog_server_cleartext_warning'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.warning'))
          .width('100%')
      }

      if (this.serverHasStatus) {
        Text(this.serverStatusMsg)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.danger'))
          .width('100%')
      }

      // The button label cannot change while the dialog is open (see the note above the
      // controllers), so a save in flight says so here instead.
      if (this.serverSaving) {
        Text($r('app.string.dialog_server_saving'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }

      // A test result is not a failure of saving, so it gets its own line and its own colour --
      // green for reachable, red for not. Reusing the status line would make "reachable" look like
      // an error.
      if (this.serverHasTest) {
        Row({ space: $r('app.float.space_tight') }) {
          SymbolGlyph(this.serverTestOk
            ? $r('sys.symbol.checkmark_circle')
            : $r('sys.symbol.exclamationmark_circle'))
            .fontSize($r('app.float.font_caption'))
            .fontColor([this.serverTestOk ? $r('app.color.status_online') : $r('app.color.danger')])
          Text(this.serverTestMsg)
            .fontSize($r('app.float.font_caption'))
            .fontColor(this.serverTestOk ? $r('app.color.status_online') : $r('app.color.danger'))
            .layoutWeight(1)
        }
        .width('100%')
        .accessibilityGroup(true)
      }

      // The reachability test is a Button in the content, not one of the dialog's buttons.
      //
      // A CustomContentDialog button dismisses the dialog as soon as its action returns, so the
      // result line had nowhere to live: tapping 测试连接 closed the dialog with the answer never
      // drawn. A Button in the content dismisses nothing, which is what a test with a result needs.
      Button(this.serverTesting
        ? $r('app.string.dialog_server_testing')
        : $r('app.string.dialog_server_test'))
        .width('100%')
        .height($r('app.float.field_height'))
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.brand_text'))
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius($r('app.float.radius_control'))
        .onClick(() => {
          this.testServerConnection();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private async loadUserProfile(): Promise<void> {
    const config = ConfigManager.getInstance();
    this.userProfile = await config.getUserProfile();
  }

  /** Show the sign-in dialog, with the fields cleared. */
  private openLoginDialog(): void {
    this.loginAccount = '';
    this.loginPassword = '';
    this.loginStepCode = '';
    this.loginStepKind = '';
    this.loginStepSecret = '';
    this.loginErrorMsg = '';
    this.loginHasError = false;
    this.loginLoading = false;
    this.loginDialogController.open();
  }

  private loginFail(message: ResourceStr): void {
    this.loginErrorMsg = message;
    this.loginHasError = true;
    // Said out loud as well, because the dialog closes on any button press.
    //
    // CustomContentDialog's buttons always dismiss the dialog once the action returns, so a line
    // drawn inside it is gone before it can be read: "请输入账号或邮箱" was never seen by anyone.
    // A toast outlives the dialog, which is the only place a rejection can be shown from here.
    this.getUIContext().getPromptAction().showToast({ message: message });
  }

  /**
   * Sign in.
   *
   * The loading flag is cleared in a finally block, so a rejection anywhere in the chain --
   * including the profile write that follows a successful login -- cannot leave the dialog showing
   * "正在登录…" forever with the button apparently dead. That was the previous behaviour: the flag
   * stayed true and nothing said why.
   */
  private async doLogin(): Promise<void> {
    if (this.loginStepKind.length === 0) {
      if (!this.loginAccount.trim()) {
        this.loginFail($r('app.string.login_need_account'));
        return;
      }
      if (!this.loginPassword.trim()) {
        this.loginFail($r('app.string.login_need_password'));
        return;
      }
    } else if (!this.loginStepCode.trim()) {
      this.loginFail($r('app.string.login_need_code'));
      return;
    }

    this.loginLoading = true;
    this.loginHasError = false;

    try {
      const step: LoginStep | undefined = this.loginStepKind.length > 0
        ? {
          kind: this.loginStepKind === 'tfa' ? 'tfa' : 'email',
          code: this.loginStepCode,
          secret: this.loginStepSecret
        }
        : undefined;
      const res = await accountLogin(this.loginAccount, this.loginPassword, undefined, step);
      if (res.success && res.user) {
        this.userProfile = res.user;
        // Fetch the book that login just earned.
        //
        // refreshAccount is what the launch path uses, and it returns early when not signed in --
        // which is exactly the state the app is in until this point. Signing in only set the
        // profile, so the stored book stayed whatever it had been, and a user who signed out and
        // back in was shown an empty device list until the next launch fetched it.
        this.refreshAccount().catch((e: Object) => {
          AppLog.w(TAG, 'account refresh after sign-in failed: %{public}s', messageOf(e));
        });
        this.loginDialogController.close();
        this.getUIContext().getPromptAction().showToast({
          message: $r('app.string.account_signed_in')
        });
        return;
      }
      // The password was accepted and the server wants a second factor. Asking here is the whole
      // point: the previous build reported this as a plain failure, so an account with 2FA on could
      // not sign in at all and the message gave no way forward.
      if (res.requires2fa === true || res.requiresVerification === true) {
        this.loginStepKind = res.requires2fa === true ? 'tfa' : 'email';
        this.loginStepSecret = res.secret ?? '';
        this.loginStepCode = '';
        this.loginHasError = false;
        this.loginErrorMsg = res.message;
        return;
      }
      this.loginFail(res.message);
    } catch (e) {
      AppLog.e(TAG, 'login failed: %{public}s', messageOf(e));
      this.loginFail($r('app.string.account_sign_in_failed'));
    } finally {
      this.loginLoading = false;
    }
  }

  /**
   * One labelled field.
   *
   * The value is read from the page's state inside the builder rather than passed in: a @Builder
   * parameter is a value, and a value captured when the dialog was built would ignore both a reset
   * and the second-factor step's switch to a code field.
   */
  @Builder
  private loginField(label: ResourceStr, placeholder: ResourceStr, isPassword: boolean,
                     isSecondStep: boolean) {
    Column({ space: $r('app.float.space_xs') }) {
      Text(label)
        .fontSize($r('app.float.font_caption'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      TextInput({
        text: isSecondStep ? this.loginStepCode
          : (isPassword ? this.loginPassword : this.loginAccount),
        placeholder: placeholder
      })
        .type(isPassword ? InputType.Password : InputType.Normal)
        .height($r('app.float.field_height'))
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.input_placeholder'))
        .backgroundColor($r('app.color.input_bg'))
        .borderRadius($r('app.float.radius_control'))
        .onChange((v: string) => {
          if (isSecondStep) {
            this.loginStepCode = v;
          } else if (isPassword) {
            this.loginPassword = v;
          } else {
            this.loginAccount = v;
          }
        })
    }
    .width('100%')
  }

  /**
   * The fields, and the line under them that says what went wrong -- or what the server wants.
   *
   * The second step replaces the password pair with a single code field on purpose: the password has
   * been accepted, and retyping it would make the server treat the call as a first step again.
   */
  @Builder
  private buildLoginContent() {
    Column({ space: $r('app.float.space_md') }) {
      if (this.loginStepKind.length === 0) {
        Column({ space: $r('app.float.space_md') }) {
          this.loginField($r('app.string.dialog_login_account'),
            $r('app.string.dialog_login_account_placeholder'), false, false)
          this.loginField($r('app.string.dialog_login_password'),
            $r('app.string.dialog_login_password_placeholder'), true, false)
        }
        .width('100%')
      } else {
        Column({ space: $r('app.float.space_md') }) {
          Text(this.loginStepKind === 'tfa'
            ? $r('app.string.login_tfa_title')
            : $r('app.string.login_email_title'))
            .fontSize($r('app.float.font_body'))
            .fontColor($r('app.color.text_title'))
            .width('100%')
          this.loginField($r('app.string.login_code_label'),
            $r('app.string.login_code_placeholder'), false, true)
        }
        .width('100%')
      }

      if (this.loginHasError) {
        Text(this.loginErrorMsg)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.danger'))
          .width('100%')
      } else if (this.loginStepKind.length > 0) {
        // The server's own words for what it wants ("enter the code from your authenticator"),
        // shown as information rather than as an error.
        Text(this.loginErrorMsg)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }

      // The submit button's label is fixed (see the note above the controllers), so a request in
      // flight is reported here -- which is where the progress the label used to carry now lives.
      if (this.loginLoading) {
        Text($r('app.string.dialog_login_submitting'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .width('100%')
      }

      // The submit control, in the content rather than on the dialog's button row.
      //
      // Two states exist only after the action returns -- the server's second factor and its
      // rejection -- and a dialog button closes on return, so both were unreachable: a 2FA account
      // could not sign in, and a wrong password closed the dialog silently.
      //
      // The label can be dynamic here: the content is rebuilt as the page's state changes, which is
      // exactly why it moved out of the button array (those are captured once, at construction).
      Button(this.loginLoading
        ? $r('app.string.dialog_login_submitting')
        : (this.loginStepKind.length > 0
          ? $r('app.string.login_code_submit')
          : $r('app.string.dialog_login_submit')))
        .width('100%')
        .height($r('app.float.touch_target_min'))
        .fontSize($r('app.float.font_body'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.on_brand'))
        .backgroundColor($r('app.color.brand'))
        .borderRadius($r('app.float.radius_control'))
        .enabled(!this.loginLoading)
        .onClick(() => {
          this.doLogin();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * Refuse an id that is not something the rendezvous server could have issued.
   *
   * The home field filters its own input, but the address book and the recent list hand over
   * whatever is stored, and a book entry is whatever the server last returned. An id that is not
   * all digits cannot resolve, so dialling it only produces a session that waits for a peer that
   * will never answer.
   */
  private refuseUnconnectableId(targetId: string): boolean {
    if (isConnectableId(targetId)) {
      return true;
    }
    this.getUIContext().getPromptAction().showToast({ message: $r('app.string.error_invalid_id') });
    return false;
  }

  /**
   * Refuse to dial this device, and say why.
   *
   * A session to itself is not a connection that fails; it is one that can never have anything on
   * the other end. The core asks for a password and then waits, which the user reads as the peer
   * being down.
   *
   * Returns false when the id is this device. A core that cannot say what this device's id is
   * allows the attempt: refusing on a missing value would block a legitimate connect whenever the
   * core is still starting.
   */
  private refuseSelfConnect(targetId: string): boolean {
    let mine = '';
    try {
      mine = getMyId();
    } catch (e) {
      AppLog.w(TAG, 'could not read this device id: %{public}s', messageOf(e));
      return true;
    }
    if (mine.length === 0 || idKey(mine) !== idKey(targetId)) {
      return true;
    }
    this.getUIContext().getPromptAction().showToast({ message: $r('app.string.error_self_id') });
    return false;
  }

  /** Route a connect request from either tab through the password step. */
  private beginConnect(targetId: string): void {
    this.connectedTargetId = targetId;
    this.pendingAction = ACTION_SESSION;
    // A password read from the store is one the user already asked to keep, so nothing is written
    // again unless they change it in the prompt.
    this.sessionPasswordRemember = true;
    // Connecting to this device is refused here, not only on the home card.
    //
    // The card checks it, but the address book and the recent list connect through this method and
    // never did -- so tapping this device's own row in either list dialled itself. The core answers
    // by asking for a password for a session nobody is on the other end of, which reads as the
    // device being unreachable rather than as the tap being wrong. One check for every entry point
    // is the only place that covers them all.
    if (!this.refuseUnconnectableId(targetId) || !this.refuseSelfConnect(targetId)) {
      return;
    }
    const config = ConfigManager.getInstance();
    const rawId = idKey(targetId);
    // Stored with the bare id and with the hostname left empty.
    //
    // This used to store the *grouped* id as `id` and the bare one as `hostname`, so Recent showed
    // "174 361 862 1" as the title and "1743618621 · 174 361 862 1" underneath -- the same number
    // twice -- while the address book named the same machine. A recent entry is only a record of
    // the id that was typed; its name comes from the account book, which the row builder looks up
    // by this id. Writing a placeholder hostname here would shadow that lookup.
    this.noteRecentPeer(rawId)
      .then(() => config.getPeerPassword(rawId))
      .then((saved: string) => {
        if (saved.length > 0) {
          // Already authorised for this peer, so go straight through. The stored password is what
          // the core will authorise with, so it has to travel with the session.
          this.sessionPassword = saved;
          this.setSessionOpen(true);
          return;
        }
        this.openPasswordDialog(targetId);
      })
      .catch((e: Object) => {
        // Started from a tap handler, so nothing above catches it: an unhandled rejection here
        // would surface as a crash rather than as a failed action. Bookkeeping the peer is not
        // worth that, so report and carry on to the password step.
        AppLog.e(TAG, 'could not record the peer: %{public}s', messageOf(e));
        this.openPasswordDialog(targetId);
      });
  }

  /**
   * Record a device as recently used.
   *
   * Written when a connection starts and again when one ends. The first call is the earliest point
   * (the list says "recently used" as soon as the user reaches for a device), but it can also arrive
   * before the settings store is open, and a write to a store that is not open is dropped -- the
   * device the user just connected to then never appears in the list at all. By the time a session
   * ends the store has certainly been opened, so repeating the write is what makes the list
   * trustworthy. Writing the same id twice costs nothing: the entry is filtered by id and unshifted.
   */
  private async noteRecentPeer(rawId: string): Promise<void> {
    const peer: StoredPeer = {
      id: rawId,
      username: '',
      hostname: '',
      alias: '',
      platform: '',
      lastConnectedTime: Date.now()
    };
    await ConfigManager.getInstance().addRecentPeer(peer);
    // Both peer lists load once when their tab is first built and a TabContent is kept alive after
    // that, so tell them to reload or the peer just connected to will not appear.
    this.peersRevision++;
  }

  /**
   * Show the password prompt for a peer.
   *
   * Guarded because it is called from both the success and the failure branch of the same
   * chain: if open() threw inside the success branch, the rejection would reach the failure
   * branch, which calls this again, and a second throw would escape as an unhandled rejection
   * -- turning a dialog that failed to appear into a crash.
   */
  private openPasswordDialog(targetId: string): void {
    this.passwordTargetId = targetId;
    // Cleared per open. The page -- and therefore this state -- outlives the dialog, so without
    // this a second prompt for the same peer would still be showing the first one's password, and
    // a second tap would resubmit it unnoticed.
    this.passwordInputValue = '';
    this.passwordRememberValue = true;
    this.passwordErrorMessage = '';
    this.passwordHasError = false;
    try {
      this.passwordDialogController.open();
    } catch (e) {
      AppLog.e(TAG, 'could not open the password dialog: %{public}s', messageOf(e));
    }
  }

  /**
   * Close without an answer, and say so.
   *
   * Every path that is not `submitPassword` goes through here, so the caller hears about a
   * dismissal once however it happened.
   */
  private dismissPasswordDialog(): void {
    this.passwordDialogController.close();
    this.handlePasswordDismissed();
  }

  /**
   * Submit the field, or say what is missing and keep the dialog open.
   *
   * Kept apart from the button's own action so the validation does not have to be written into a
   * builder: a dialog button closes the dialog when it returns, and this has to be able to refuse.
   */
  private submitPassword(): void {
    if (!this.passwordInputValue.trim()) {
      this.passwordErrorMessage = $r('app.string.password_required');
      this.passwordHasError = true;
      // Said out loud as well: the dialog's button closes it as the action returns, so the line
      // above is never read. And the home card has to be told nothing is being opened -- without
      // this signal it kept saying "正在打开会话…" for the rest of the app's life, which is the
      // bug the cancel path already fixed for its own way out.
      this.getUIContext().getPromptAction().showToast({
        message: $r('app.string.password_required')
      });
      this.handlePasswordDismissed();
      return;
    }
    this.handlePasswordVerified(this.passwordInputValue.trim(), this.passwordRememberValue);
    this.passwordDialogController.close();
  }

  /**
   * What goes between the dialog's title and its buttons.
   *
   * The target id, the field, its error line and the remember box -- the parts the dialog cannot know
   * about.
   */
  @Builder
  private buildPasswordContent() {
    Column({ space: $r('app.float.space_md') }) {
      Text(this.passwordTargetId)
        .fontSize($r('app.float.font_subtitle'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.brand_text'))
        .width('100%')

      Column({ space: $r('app.float.space_tight') }) {
        TextInput({
          text: this.passwordInputValue,
          placeholder: $r('app.string.dialog_password_placeholder')
        })
          .type(InputType.Password)
          .height($r('app.float.field_height'))
          .fontSize($r('app.float.font_body'))
          .fontColor($r('app.color.input_text'))
          .placeholderColor($r('app.color.input_placeholder'))
          .backgroundColor($r('app.color.input_bg'))
          .borderRadius($r('app.float.radius_control'))
          .onChange((val: string) => {
            this.passwordInputValue = val;
            this.passwordErrorMessage = '';
            this.passwordHasError = false;
          })

        if (this.passwordHasError) {
          Text(this.passwordErrorMessage)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.danger'))
            .width('100%')
        }
      }
      .width('100%')

      Row() {
        Checkbox({ name: 'remember', group: 'pwd' })
          .select(this.passwordRememberValue)
          .selectedColor($r('app.color.brand'))
          .onChange((value: boolean) => {
            this.passwordRememberValue = value;
          })

        Text($r('app.string.dialog_password_remember'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_body'))
          .margin({ left: 4 })

        Blank()
      }
      .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  /**
   * Open or close the session, with the move between the two.
   *
   * A session replaces the entire shell -- title bar, tabs and all -- so without this the app cuts
   * straight from a list to a full-screen desktop with nothing tying the two together. It is the
   * largest change of context in the app, which is why it is the one that gets a transition.
   *
   * The state change has to happen inside animateTo for the page's transition to run at all, and
   * the curve is a spring because this is a direct response to a tap: it should start immediately
   * and settle, rather than ease in the way a longer, self-paced animation does.
   */
  private setSessionOpen(open: boolean): void {
    this.getUIContext().animateTo({ curve: curves.springMotion(0.38, 0.86) }, () => {
      this.isInRemoteSession = open;
    });
  }

  /** Open or close the file transfer, with the same arrival as a session. */
  private setFileTransferOpen(open: boolean): void {
    this.getUIContext().animateTo({ curve: curves.springMotion(0.38, 0.86) }, () => {
      this.isInFileTransfer = open;
    });
  }

  /**
   * Start a file transfer to a peer.
   *
   * The password step is shared with connecting, because the core authorises a transfer the same
   * way it authorises a session and there is no reason to ask twice for what it already has.
   */
  private beginFileTransfer(targetId: string): void {
    // A transfer to this device is as meaningless as a session to it, and goes through the same
    // door; see refuseSelfConnect and refuseUnconnectableId.
    if (!this.refuseUnconnectableId(targetId) || !this.refuseSelfConnect(targetId)) {
      return;
    }
    this.connectedTargetId = targetId;
    this.pendingAction = ACTION_FILE_TRANSFER;
    // A password already in the store was kept on purpose, so it stays kept. A new one typed into
    // the prompt is written by the file page, on the peer's first reply -- see
    // FileTransferPage.rememberAcceptedPassword for why that is the right moment.
    this.sessionPasswordRemember = true;
    const config = ConfigManager.getInstance();
    const rawId = targetId.replace(/\s+/g, '');
    config.getPeerPassword(rawId).then((saved: string) => {
      if (saved.length > 0) {
        this.sessionPassword = saved;
        this.setFileTransferOpen(true);
        return;
      }
      this.openPasswordDialog(targetId);
    }).catch((e: Object) => {
      AppLog.e(TAG, 'could not read the saved password: %{public}s', messageOf(e));
      this.openPasswordDialog(targetId);
    });
  }

  /**
   * How the session page arrives and how it leaves.
   *
   * A session takes the whole screen, and a full-screen page in this system moves sideways: it comes
   * in from the right edge and leaves the way it came, which is the same motion as opening a page
   * anywhere else on the device. It used to rise and scale under a fade, which is the motion for
   * something appearing over the page rather than for a page in its own right -- and a session is
   * the most page-like thing this app has.
   *
   * The inward and outward halves carry the same duration. A dismissal that is quicker than the
   * entrance reads as the interface hurrying the user, which is the opposite of what a page going
   * back where it came from should feel like.
   */
  private sessionTransition(): TransitionEffect {
    return TransitionEffect.asymmetric(
      TransitionEffect.translate({ x: '100%' })
        .animation({ duration: PAGE_TRANSITION_MS, curve: Curve.Friction }),
      TransitionEffect.translate({ x: '100%' })
        .animation({ duration: PAGE_TRANSITION_MS, curve: Curve.Friction })
    );
  }

  /**
   * Take the password the dialog collected and open what it was collected for.
   *
   * Nothing is stored here, deliberately. This password has not been verified by anyone yet: the
   * core only finds out whether it is right when the session dials the peer, and that answer comes
   * back on the session page. Saving it now meant a typo was written to the store, and since the
   * connect flow reads its password from that same store, the next attempt used the typo instead
   * of asking -- so a user who corrected their password was still rejected with the old one.
   *
   * The session page stores it once the picture arrives (`rememberAcceptedPassword`), and the
   * file page does the same when the peer first describes itself -- both are the first moment
   * anything is known about whether the password works. So "remember" is not acted on here: it is
   * passed down through `sessionPasswordRemember`, together with the password.
   *
   * Unticking it is acted on here, though: that is a user saying "stop keeping this", and there is
   * nothing to verify before forgetting one.
   *
   * The destination is also chosen here rather than assumed: a transfer that needed a password
   * used to come back into a desktop session, because this opened a session unconditionally.
   */
  private handlePasswordVerified(password: string, remember: boolean): void {
    // Hand the password to the session: the core needs it to authorise the connection, and this
    // is the only place it is available in clear.
    this.sessionPassword = password;
    this.sessionPasswordRemember = remember;
    if (!remember) {
      const rawId = this.connectedTargetId.replace(/\s+/g, '');
      ConfigManager.getInstance().removePeerPassword(rawId).catch((e: Object) => {
        AppLog.w(TAG, 'could not forget the peer password: %{public}s', messageOf(e));
      });
    }
    if (this.pendingAction === ACTION_FILE_TRANSFER) {
      this.setFileTransferOpen(true);
    } else {
      this.setSessionOpen(true);
    }
  }

  /**
   * The password dialog was closed without an answer.
   *
   * Nothing was connected, so the home page's "正在打开会话…" line is no longer true and has to be
   * taken back -- otherwise closing the prompt leaves the card claiming a connection that was
   * never attempted. The same signal a finished session sends; see attemptRevision.
   */
  private handlePasswordDismissed(): void {
    this.attemptRevision++;
  }

  private async handleLogout(): Promise<void> {
    try {
      await accountLogout();
    } catch (e) {
      AppLog.e(TAG, 'logout failed: %{public}s', messageOf(e));
    }
    // Clear the UI state regardless: leaving the profile on screen after the user asked to sign
    // out would contradict the action they took.
    this.userProfile = emptyProfile();
  }

  build() {
    Stack() {
      // Background layer. This is the only thing that bleeds under the status bar and the
      // gesture indicator, which is what removes the window-coloured strip at the top and
      // bottom. Everything else is a sibling that does NOT expand, so the system insets it
      // into the safe area automatically -- expandSafeArea applies per component, and that
      // is the whole mechanism. No avoid-area arithmetic is needed.
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor($r('app.color.bg_page'))
        .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

      if (this.isInFileTransfer) {
        FileTransferPage({
          targetId: this.connectedTargetId,
          password: this.sessionPassword,
          rememberPassword: this.sessionPasswordRemember,
          onExit: () => {
            this.setFileTransferOpen(false);
          }
        })
          .width('100%')
          .height('100%')
          .transition(this.sessionTransition())
      } else if (this.isInRemoteSession) {
        RemoteSessionPage({
          targetId: this.connectedTargetId,
          password: this.sessionPassword,
          rememberPassword: this.sessionPasswordRemember,
          onDisconnect: () => {
            this.setSessionOpen(false);
            this.attemptRevision++;
            // The session that just ended is the strongest evidence of a recent device, and by
            // now the settings store is open; see noteRecentPeer.
            this.noteRecentPeer(idKey(this.connectedTargetId)).catch((e: Object) => {
              AppLog.w(TAG, 'could not record the recent device: %{public}s', messageOf(e));
            });
          },
          onFileTransfer: () => {
            // The transfer is its own connection, so the session goes first and the transfer takes
            // the screen. Both at once would be two sessions to the same peer with one invisible.
            this.setSessionOpen(false);
            this.beginFileTransfer(this.connectedTargetId);
          }
        })
          .width('100%')
          .height('100%')
          .transition(this.sessionTransition())
      } else {
        // Keyed by the title's subtitle so a change to it rebuilds the container; see titleBarEpoch.
        ForEach([this.titleBarEpoch], (epoch: number) => {
          this.buildShell()
        }, (epoch: number) => epoch.toString())
      }
    }
    .width('100%')
    .height('100%')
  }

  /**
   * The app's shell: the platform's navigation container, with the platform's title bar.
   *
   * This replaced a Column holding a title bar above a Tabs component. Two things come with the
   * container that neither of those could do:
   *
   *   - The title is a LARGE title that collapses as the content scrolls. It is one component
   *     throughout -- it shrinks and takes a material as it goes -- so there is no second, small
   *     title to hand over to and nothing to keep in sync. That hand-off is what made the previous
   *     bar look like a header that merely sat at the top.
   *   - The bar can carry the system's immersive material, which a hand-built Row cannot: the
   *     system renders it in a navigation title bar and nowhere else.
   *
   * The scroll distance comes from the scroller bound below. enableComponentSafeArea is what keeps
   * the large title and the first row of content from drawing over each other.
   */
  @Builder
  private buildShell() {
    HdsNavigation() {
      this.buildTabs()
    }
    .hideNavBar(false)
    .mode(NavigationMode.Stack)
    .titleMode(HdsNavigationTitleMode.FULL)
    .bindToScrollable([this.shellScroller, this.bookScroller, this.settingsScroller, this.remoteScroller])
    // The collapse the platform provides: the title area hides while the content is scrolled up and
    // returns when the list is back at the top.
    //
    // SCROLL_UP_TO, not the blend mode. Blend interpolates the title against the scroll offset on
    // every frame, so a hand that wobbles by a few vp -- which a thumb on a phone does constantly --
    // drags the title back in and out; that is what was read as the title "bouncing open". With
    // SCROLL_UP_TO the state changes once per gesture direction, and hideOffset keeps the first
    // few vp of movement from counting at all.
    .dynamicHideTitleBar({
      hideTitleArea: true,
      hideBottomBuilder: true,
      hideStatusBar: false,
      mode: HideMode.SCROLL_UP_TO,
      hideOffset: 12
    })
    .titleBar({
      content: {
        // The title names the page it is over rather than the app, because the title bar belongs to
        // the page. On the address book it is the book's own name -- that is what the list below is,
        // and the title itself is what changes which book that is.
        title: {
          mainTitle: this.pageTitle(),
          subTitle: this.serverLabelValue()
        },
        menu: { value: this.titleBarMenu() },
        // No bottomBuilder: the search field lives in the address book's own page instead.
        //
        // It was here, so that it would retreat with the title on scroll. HDS renders this panel
        // once per navigation level rather than once for the bar, and this shell has a tab layer
        // under the title bar -- so the field was built twice, the second copy landing at the
        // bottom of the page on top of the tab bar. Measured with a probe builder through
        // uitest dumpLayout: NavBarContent held [title panel, Tabs, a second copy] twice over, and
        // removing this option took the count from three search fields to zero.
        //
        // The field now sits at the top of the address book's list, where it is built once by the
        // page that owns it.
      },
      style: {
        // Transparent at the top of the list, blurred once it has been scrolled.
        scrollEffectOpts: {
          enableScrollEffect: true,
          scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR
        },
        systemMaterialEffect: this.shellMaterial(),
        originalStyle: this.titleBarOriginalStyle(),
        scrollEffectStyle: this.titleBarScrolledStyle()
      },
      // enableComponentSafeArea is deliberately NOT set. It does stop the large title overlapping
      // the first card -- by holding the content below the bar -- but it also means content can
      // never pass under the bar, so the bar's transparency and its scroll blur have nothing to
      // show and the whole area reads as a blank band. The room is reserved inside the content
      // instead (CONTENT_TOP_INSET), which leaves the content free to scroll under the bar.
      enableComponentSafeArea: false
    })
    .width('100%')
    .height('100%')
    // Inset the content clear of the status bar and the gesture bar, which the full-screen
    // window no longer does for us. The background layer underneath still bleeds, so the page
    // reads as full screen while nothing sits under a system bar.
    .padding({
      top: this.getUIContext().px2vp(this.insets.statusBarPx),
      bottom: this.getUIContext().px2vp(this.insets.navIndicatorPx)
    })
    // One sheet for both of the shell's panels, chosen by kind. See sheetKind.
    .bindSheet(this.sheetOpen, this.buildSheet(), {
      height: SheetSize.MEDIUM,
      dragBar: false,
      // A bottom sheet below 600vp, a floating panel above it: the platform picks by itself.
      preferType: SheetType.POPUP,
      showClose: true,
      onDisappear: () => {
        this.sheetOpen = false;
      }
    })
  }

  /**
   * What the title bar calls the page it is over.
   *
   * The address book names itself after the book on screen, because that is what the list is: with
   * several books synced, "设备" would not say which one is being shown.
   */
  private pageTitle(): ResourceStr {
    if (this.currentTab === 1) {
      return this.selectedBook >= 0 && this.selectedBook < this.bookNames.length
        ? this.bookLabel(this.selectedBook)
        : $r('app.string.ab_all');
    }
    return this.currentTab === 2 ? $r('app.string.tab_settings') : $r('app.string.tab_remote');
  }

  /**
   * What to call an address book on screen.
   *
   * The account's own book is named by the server, and the core identifies it by that exact string
   * -- "My address book" is a key, not a label, and renaming it would stop the app recognising the
   * book. So it is translated for display and left alone everywhere else.
   */
  private bookLabel(index: number): ResourceStr {
    return bookDisplayName(index >= 0 && index < this.bookNames.length ? this.bookNames[index] : '');
  }

  /**
   * The title bar's trailing actions.
   *
   * These are page-level actions, which is what the platform keeps in the menu: the server is about
   * the whole app, and the book chooser belongs to the address book page, where picking another
   * book is the one thing the title can do that the list cannot.
   */
  private titleBarMenu(): Array<HdsNavigationMenuItemOptions> {
    const menu: Array<HdsNavigationMenuItemOptions> = [];
    // The book switcher is its own control, not an entry inside the overflow menu: it changes what
    // the page is rather than adjusting it, so it should not read as one setting among several.
    //
    // It cannot be the title itself, which is what the design calls for. The title bar's text is a
    // plain string -- there is no builder for it -- and its one custom slot, stackBuilder, draws
    // BELOW the bar's reserved area, where the content covers it and swallows the tap. Measured on
    // device: the chip laid out at y=633 while the content began at y=616, and tapping it did
    // nothing. So the affordance sits beside the title instead of on it.
    if (this.currentTab === 1 && this.bookNames.length > 1) {
      const books: HdsNavigationMenuItemOptions = {
        content: {
          icon: $r('sys.symbol.book'),
          label: $r('app.string.ab_switch_book'),
          action: () => {
            this.sheetKind = SHEET_BOOK;
            this.sheetOpen = true;
          }
        }
      };
      menu.push(books);
    }
    // The magnifier puts the cursor in the search field.
    //
    // It used to scroll the list to the top, which was right while the field lived in the title
    // bar's collapsible panel and came back with it. The field is a fixed row above the list now,
    // so it is always in view and scrolling to the top moved nothing -- the button did nothing at
    // all when the list was already there, which is exactly when it gets pressed. Asking for focus
    // is what a search button is for: it opens the keyboard and hands over the field.
    if (this.currentTab === 1) {
      const search: HdsNavigationMenuItemOptions = {
        content: {
          icon: $r('sys.symbol.magnifyingglass'),
          label: $r('app.string.ab_search_hint'),
          action: () => {
            this.bookScroller.scrollEdge(Edge.Top);
            this.getUIContext().getFocusController().requestFocus(ADDRESS_BOOK_SEARCH_KEY);
          }
        }
      };
      menu.push(search);
    }
    const more: HdsNavigationMenuItemOptions = {
      content: {
        icon: $r('sys.symbol.dot_grid_2x2'),
        label: $r('app.string.common_more'),
        action: () => {
          this.sheetKind = SHEET_MORE;
          this.sheetOpen = true;
        }
      }
    };
    menu.push(more);
    return menu;
  }

  /**
   * The page's overflow menu.
   *
   * A sheet rather than a row of icons in the bar. The bar has room for one action before it starts
   * competing with the title, and this page has three kinds of choice to offer: which list to look
   * at, which book that list is drawn from, and the server the whole app talks to.
   *
   * Moving the list choice here is what let the sub-tab row go. A row of three chips under a title
   * that already said "address book" was saying the same thing twice, and it cost the list a
   * permanent strip of screen.
   */
  @Builder
  private buildMoreSheet() {
    Column({ space: $r('app.float.space_lg') }) {
      Text($r('app.string.common_more'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        // Clears the sheet's own close control, as in the book chooser.
        .padding({ top: $r('app.float.sheet_top_inset') })

      Scroll() {
        Column({ space: $r('app.float.space_sm') }) {
          if (this.currentTab === 1) {
            this.sectionLabel($r('app.string.ab_view'))
            ForEach(this.viewChoices(), (choice: ViewChoice) => {
              HdsListItemCard({
                textItem: {
                  primaryText: { text: choice.label },
                  secondaryText: { text: choice.hint },
                  primarySuffixSymbol: this.chosenMark(this.selectedView === choice.index)
                },
                onClick: () => {
                  this.selectedView = choice.index;
                }
              })
                .width('100%')
            }, (choice: ViewChoice) => choice.index.toString())

          }

          this.sectionLabel($r('app.string.settings_server'))
          HdsListItemCard({
            textItem: {
              primaryText: { text: $r('app.string.settings_server_configure') },
              secondaryText: { text: this.serverLabelValue() }
            },
            onClick: () => {
              this.sheetOpen = false;
              this.openServerSettings();
            }
          })
            .width('100%')
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 20 })
  }

  /** A heading inside the overflow sheet. */
  @Builder
  private sectionLabel(title: ResourceStr) {
    Text(title)
      .fontSize($r('app.float.font_caption'))
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .margin({ top: 4 })
  }

  /**
   * The mark on the entry that is currently chosen.
   *
   * A trailing symbol rather than a leading icon: the list card's text item is the only part of it
   * whose shape this app names, and a check on the right is where the platform puts "you are here"
   * in a list of choices.
   */
  private chosenMark(selected: boolean): TextSymbolGlyphOptions | undefined {
    return selected ? { symbol: $r('sys.symbol.checkmark') } : undefined;
  }

  /** The three lists the address book page can show, as the overflow menu's first group. */
  private viewChoices(): ViewChoice[] {
    return [
      { index: 0, label: $r('app.string.ab_tab_book'), hint: $r('app.string.ab_view_book_hint') },
      { index: 1, label: $r('app.string.ab_tab_fav'), hint: $r('app.string.ab_view_fav_hint') },
      { index: 2, label: $r('app.string.ab_tab_recent'), hint: $r('app.string.ab_view_recent_hint') }
    ];
  }

  /**
   * Whichever of the shell's panels is up.
   *
   * One root with the choice inside it. A @Builder renders one node, so a bare if/else between two
   * builders is not something the framework can mount -- and the failure is silent: the sheet simply
   * never appears, which is what happened here.
   */
  @Builder
  private buildSheet() {
    Column() {
      if (this.sheetKind === SHEET_BOOK) {
        this.buildBookPicker()
      } else {
        this.buildMoreSheet()
      }
    }
    .width('100%')
    .height('100%')
  }

  /**
   * The book chooser, opened from the title bar's book control.
   *
   * A sheet rather than a dropdown: the list can run long, and a half-modal panel is the platform's
   * own answer to choosing out of one -- the same one the filters use.
   */
  @Builder
  private buildBookPicker() {
    Column({ space: $r('app.float.space_md') }) {
      // The top inset is not decoration: the sheet draws its own close control in this corner.
      Text($r('app.string.ab_switch_book'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        .padding({ top: $r('app.float.sheet_top_inset') })

      ForEach(this.bookChoices(), (index: number) => {
        HdsListItemCard({
          textItem: {
            primaryText: {
              text: index < 0 ? $r('app.string.ab_all') : this.bookLabel(index)
            },
            primarySuffixSymbol: this.chosenMark(this.selectedBook === index)
          },
          onClick: () => {
            this.selectedBook = index;
            this.sheetOpen = false;
          }
        })
          .width('100%')
      }, (index: number) => 'pick' + index.toString())
    }
    .width('100%')
    .height('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 20 })
  }

  /** The chooser's entries: every book, and "all" in front of them when there is a choice. */
  private bookChoices(): number[] {
    const out: number[] = [-1];
    for (let i = 0; i < this.bookNames.length; i++) {
      out.push(i);
    }
    return out;
  }

  @Builder
  private buildTabs() {
    // HdsTabs from the UI Design Kit, replacing the built-in Tabs.
    //
    // barOverlap(true) is what makes the bar float rather than occupy layout space, and
    // barBottomMargin must be non-zero for the lift to show. Without barOverlap the bar keeps
    // full width and reserves its own row -- measured on device as items spanning the whole
    // 0..1276 with the bar flush at the screen edge, which is exactly "not floating".
    //
    // On the wide breakpoint the same component is used as a vertical side rail, where
    // overlap is off because a rail sits beside the content rather than over it.
    HdsTabs({
      barPosition: usesSideNavigation(this.breakpoint) ? BarPosition.Start : BarPosition.End,
      controller: this.tabsController
    }) {
      TabContent() {
        this.buildScrollableTab(0)
      }
      .tabBar(new BottomTabBarStyle(this.tabSymbol($r('sys.symbol.remote_control_component')), $r('app.string.tab_remote')))

      TabContent() {
        this.buildScrollableTab(1)
      }
      .tabBar(new BottomTabBarStyle(this.tabSymbol($r('sys.symbol.pc_and_phone_fill')), $r('app.string.tab_devices')))

      TabContent() {
        this.buildScrollableTab(2)
      }
      .tabBar(new BottomTabBarStyle(this.tabSymbol($r('sys.symbol.gearshape')), $r('app.string.tab_settings')))
    }
    .width('100%')
    .layoutWeight(1)
    // The title names the page, so it has to follow the tab. onChange rather than onTabBarClick:
    // the title should change when the page has, not while it is still sliding.
    .onChange((index: number) => {
      this.currentTab = index;
    })
    // In the vertical layout barHeight is the RAIL'S HEIGHT, not a row's thickness -- the system
    // defaults it to the whole Tabs height for exactly that reason. The 65 written here was meant
    // for the bottom bar and was applied in both, so on a tablet the rail was a 65vp strip at one
    // end with the three tabs squeezed into it and the rest of the height empty. A value below 0
    // is the documented way to ask for the component's own default, which is the full height.
    // A rail is as wide as its label plus air, not as wide as its icon: see sideRailWidth.
    .barWidth(usesSideNavigation(this.breakpoint)
      ? sideRailWidth(this.breakpoint) : TAB_BAR_WIDTH)
    .barHeight(usesSideNavigation(this.breakpoint) ? BAR_HEIGHT_DEFAULT : TAB_BAR_HEIGHT)
    .barOverlap(!usesSideNavigation(this.breakpoint))
    .vertical(usesSideNavigation(this.breakpoint))
    .scrollable(false)
    .backgroundColor(Color.Transparent)
    .barFloatingStyle({
      // Explicit widths per band, otherwise the pill keeps the full width once the style
      // engages and only the margins move.
      barWidth: { smallWidth: 260, mediumWidth: 320, largeWidth: 420 },
      barBottomMargin: 20,
      // A tinted gradient under the bar so content fades out behind it instead of being cut
      // off at a hard edge.
      gradientMask: { maskColor: $r('app.color.bar_fade_tint'), maskHeight: 72 },
      // The same material as the title bar, so the two ends of the app are lit alike. The system
      // renders it only when the bar is horizontal, overlapped and at the end -- and this one is
      // all three, because the vertical rail layout turns overlap off.
      //
      // Only in that horizontal case, then: asking for it on the rail is a request the component
      // cannot honour, and the rail was left as a flat slab next to a blurred title bar.
      systemMaterialEffect: usesSideNavigation(this.breakpoint) ? undefined : this.shellMaterial()
    })
  }

  /**
   * One tab's icon, as a system symbol rather than a bundled SVG.
   *
   * The three tab marks were hand-drawn SVG paths in this app's own media folder. They were the only
   * icons in the app that were, and they showed it: a different stroke weight from every
   * SymbolGlyph around them, and a fill that had to be a literal colour because an SVG cannot pick
   * up the theme. The system's own symbols are drawn by the same font as everything else and follow
   * the tab bar's own selected/unselected colours without being told.
   *
   * `normal` and `selected` are both given, because the tab bar's default selected colour is the
   * system accent rather than this app's brand.
   */
  private tabSymbol(symbol: Resource): TabBarSymbol {
    const size = tabIconSize(this.breakpoint);
    return {
      normal: new SymbolGlyphModifier(symbol)
        .fontSize(size)
        .fontColor([$r('app.color.text_secondary')]),
      selected: new SymbolGlyphModifier(symbol)
        .fontSize(size)
        .fontColor([$r('app.color.brand_text')])
    };
  }

  /**
   * A tab's body. Content is width-capped and centred so a wide 2in1 window does not
   * stretch text lines to the point of being hard to read.
   *
   * The address book is the exception to the Scroll wrapper: it is built from a List, which does
   * its own scrolling and recycling, and nesting the two makes the inner list unable to size
   * itself -- it would either grow without bound or scroll as one oversized row.
   */
  @Builder
  private buildScrollableTab(index: number) {
    // Single root component: a @Builder renders one node, so the branches live inside it rather
    // than choosing between two roots.
    Column() {
      if (index === 1) {
        // The address book brings its own List, which does its own scrolling and recycling.
        // Nesting it in a Scroll makes the list unable to size itself -- it would either grow
        // without bound or scroll as one oversized row.
        AddressBookTab({
          // Values, not bindings: the tab is a V2 component, and V2 has no two-way binding. What
          // the tab reads arrives as a value, and what it would once have written back arrives as
          // one of the change callbacks below -- this page stays the owner of all four.
          bookNames: this.bookNames,
          bookFilter: this.selectedBook,
          subTab: this.selectedView,
          query: this.searchQuery,
          onBookNamesChange: (value: string[]) => {
            this.bookNames = value;
          },
          onBookFilterChange: (value: number) => {
            this.selectedBook = value;
          },

          onQueryChange: (value: string) => {
            this.searchQuery = value;
          },
          bookScroller: this.bookScroller,
          peersRevision: this.peersRevision,
          // The bar floats over the content, so the list needs room at its end. Passed in rather
          // than padded onto the container: the list has to reach the screen edge for its content
          // to pass under the bar, which is what the bar's translucent material is for.
          contentBottomInset: usesSideNavigation(this.breakpoint) ? 24 : 104,
          contentTopInset: CONTENT_TOP_INSET,
          onConnect: (targetId: string) => {
            this.beginConnect(targetId);
          },
          // The remote tab's recent list reads the same local store the address book just
          // cleared, and a TabContent stays alive after its first build.
          onPeerRemoved: () => {
            this.peersRevision++;
          }
        })
          .width('100%')
          .layoutWeight(1)
      } else if (index === 0) {
        // The remote tab brings its own List too, now that its sections are ListItemGroups in the
        // platform's card style. Same reason as the address book: a List nested in a Scroll cannot
        // size itself, so the card sections would either grow without bound or scroll as one row.
        //
        // The page padding and the room for the title bar are applied inside that list rather than
        // here, because the list is what scrolls.
        RemoteTab({
          peersRevision: this.peersRevision,
          attemptRevision: this.attemptRevision,
          scroller: this.remoteScroller,
          contentTopInset: CONTENT_TOP_INSET,
          contentBottomInset: usesSideNavigation(this.breakpoint) ? 24 : 104,
          onConnect: (targetId: string) => {
            this.beginConnect(targetId);
          },
          onOpenServerSettings: () => {
            this.openServerSettings();
          }
        })
          .width('100%')
          .layoutWeight(1)
          .padding({ left: pagePadding(this.breakpoint), right: pagePadding(this.breakpoint) })
      } else {
        Scroll(this.shellScroller) {
          Column() {
            SettingsTab({
              userProfile: this.userProfile,
              serverLabel: this.serverLabelValue(),
              serverRevision: this.serverRevision,
              onLogin: () => {
                this.openLoginDialog();
              },
              onLogout: () => {
                this.handleLogout();
              },
              onOpenServerSettings: () => {
                this.openServerSettings();
              }
            })
          }
          .width('100%')
          .constraintSize({
            maxWidth: maxContentWidth(this.breakpoint) > 0
              ? maxContentWidth(this.breakpoint) : NO_CONSTRAINT
          })
          .padding({
            left: pagePadding(this.breakpoint),
            right: pagePadding(this.breakpoint),
            // Room for the large title, applied INSIDE the scroll rather than by holding the
            // content below the bar: this way the first card clears the title at rest and the
            // content scrolls under the bar as soon as the list moves, which is what the bar's
            // transparency and its scroll blur are there to show.
            top: CONTENT_TOP_INSET,
            // The bar floats over the content (barOverlap), so the content has to leave room for
            // it: the bar is 65vp tall with a 20vp lift, plus room to scroll past comfortably.
            bottom: usesSideNavigation(this.breakpoint) ? 24 : 104
          })
        }
        .width('100%')
        .layoutWeight(1)
        .align(Alignment.Top)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .layoutWeight(1)
    .padding({
      // The address book manages its own bottom room through the list's content offset, so the
      // container must not also inset it -- doing both would leave a band of empty background
      // under the last card, with the floating bar over it.
      left: index === 1 ? pagePadding(this.breakpoint) : 0,
      right: index === 1 ? pagePadding(this.breakpoint) : 0,
      top: index === 1 ? 12 : 0,
      bottom: 0
    })
  }
}




