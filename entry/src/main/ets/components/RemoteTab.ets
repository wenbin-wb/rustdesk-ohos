/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
/**
 * Remote tab: connect to a peer, and show this device's own ID and one-time password.
 *
 * The device ID comes from the Rust core through the Node-API bridge, so it is the real
 * value a peer must type. It previously came from a locally generated random number,
 * which connected to nothing.
 */


import { AppLog } from '../common/AppLog';
import { PeerCard } from './PeerCard';
import { PeerActionSheet } from './PeerActionSheet';
import { ChipGroup, ChipGroupItemOptions, CustomContentDialog, promptAction } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { getMyId, LanPeer, getLanPeerList } from '../platform/RustDeskBridge';
import { ConfigManager, StoredPeer } from '../platform/ConfigStorage';
import {
  loadStoredPeers, StoredPeerInfo, loadAddressBook, AddressBook, AbPeer,
  queryOnlines, peerHasPassword, removePeer, forgetPeerPassword
} from '../platform/RustDeskBridge';
import { applyAlias, readNote, writeNote } from '../common/PeerNotes';
import { EmptyState } from './ui/EmptyState';
import { formatId, idKey, isConnectableId } from '../common/PeerId';
import { EventBus } from '../common/event-bus';
import { record } from '../common/Diagnostics';
import { presence } from '../common/Presence';
import { messageOf } from '../common/errors';
import { onAppLifecycleChange } from '../common/AppLifecycle';
import { ClipboardBridge } from '../platform/ClipboardBridge';
import { TITLE_BAR_HEIGHT_FULL, SWIPE_ACTION_WIDTH } from '../common/NavigationMetrics';

const DOMAIN = 0x0000;
const TAG = 'RustDeskRemote';

/**
 * The gap between the list's sections, in vp.
 *
 * A number rather than a resource because `List({ space })` takes a plain number, not a Length.
 * The settings page keeps the same constant for the same reason.
 */
const LIST_GAP = 12;

/** How often the server is asked which listed devices are online. */
const ONLINE_POLL_MS = 15000;

/** One day in milliseconds: the width of the recent list's day headings. */
const ONE_DAY_MS = 24 * 60 * 60 * 1000;
/**
 * How often the device ID is re-read while the core has not given one yet.
 *
 * The core answers it once it has started; on a cold start the page is built first, and there is
 * nothing to wait for but time. Two seconds is short enough that the field fills in while the user
 * is still looking at it, and the timer stops on the first answer.
 */
const ID_RETRY_MS = 2000;
/**
 * This tab's name on the event bus.
 *
 * The bus delivers to subscribers in registration order, and the name is how it reports a fault.
 */
const PRESENCE_OWNER = 'remote-tab';

/** One heading of the recent list: today, yesterday, or everything older. */
interface RecentSection {
  /** Stable key: the heading is a resource and must not be the identity. */
  key: string;
  /** Empty for the single section a one-day list has. */
  title: ResourceStr;
  devices: StoredPeer[];
}

/** The fields the shared device action sheet needs, from either a recent entry or a LAN peer. */
interface RemotePeerSheetTarget {
  id: string;
  title: string;
  subtitle: string;
  platform: string;
  online: boolean;
  showPresence: boolean;
  hasPassword: boolean;
  showManagement: boolean;
}

/** The presence answer the core queues, as `callback_query_onlines`. */
interface PresenceEvent {
  name?: string;
  /** Ids that are online, comma separated. */
  onlines?: string;
  /** Ids that are not, comma separated. */
  offlines?: string;
}

/** Split a comma-separated id list, dropping empties. */
function splitIds(csv: string | undefined): string[] {
  if (!csv) {
    return [];
  }
  const out: string[] = [];
  for (const part of csv.split(',')) {
    const id = part.trim();
    if (id.length > 0) {
      out.push(id);
    }
  }
  return out;
}

@ComponentV2
export struct RemoteTab {
  /** Called when the user asks to connect to `targetId`. */
  @Event onConnect: (targetId: string) => void = () => {};
  /** Called when the user asks for a file transfer to `targetId`. */
  @Event onFileTransfer: (targetId: string) => void = () => {};
  /** Called to open the server settings dialog. */
  @Event onOpenServerSettings: () => void = () => {};

  @Local private remoteIdInput: string = '';
  /** Whether the ID scanner is up. */
  @Local private scanning: boolean = false;
  @Local private myId: string = '';
  @Local private connectionStatus: ResourceStr = $r('app.string.status_ready');

  /**
   * Whether {@link connectionStatus} is saying something.
   *
   * The card used to carry a permanent grey pill reading "就绪" under the connect button: a status
   * line broadcasting that nothing was happening. It is a status line now -- it appears when a
   * request is sent or something is refused, and is absent the rest of the time.
   */
  @Local private statusShown: boolean = false;
  /** Whether the line above is the "opening the session" message, so it can be taken back. */
  private connecting: boolean = false;
  @Local private subTab: number = 0;
  @Local private recentDevices: StoredPeer[] = [];
  /** The device whose action sheet is open, and whether it is showing. */
  private peerSheet: RemotePeerSheetTarget | null = null;
  @Local private peerSheetOpen: boolean = false;
  private pendingPeerAction: (() => void) | null = null;

  /**
   * The account's address book, read alongside the recent list.
   *
   * The recent list alone cannot name a device -- it only ever recorded the id that was typed --
   * so the same machine read as a number here and as its own name in the devices tab. Read once
   * with the list rather than per row: a row builder runs on every frame of a scroll.
   */
  @Local private addressBook: AddressBook = {};

  /** Whether the device-ID code is on screen. */

  /**
   * Peers the core has heard from on the local network.
   *
   * Refreshed on a timer while the LAN sub-tab is showing, because discovery is continuous in the
   * core: a peer that announces itself a second after the tab opens should appear without the
   * user having to leave and come back.
   */
  @Local private lanPeers: LanPeer[] = [];
  private lanTimerId: number = -1;

  /**
   * Incremented by the page whenever the stored peer list changes.
   *
   * This tab loads once, in aboutToAppear, and a TabContent stays alive after it has been
   * shown, so without this the recent list would keep showing its first-build contents.
   */
  @Param peersRevision: number = 0;

  /** Called after a device is removed, so the page can tell the address book to reload. */
  @Event onPeerRemoved: () => void = () => {};

  /** Room at the bottom for the floating bar; the title bar's safe area is the navigation's own. */
  @Param contentBottomInset: number = 0;
  /**
   * The list's scroller, so the shell's title bar can follow it.
   *
   * A @Param, not a plain member: V2 does not let the page initialize a plain member. Not a @Prop
   * either -- a @Prop would copy the handle, and the copy would scroll a list the title bar never
   * sees, whereas a @Param hands over the page's own object.
   */
  @Param scroller: Scroller = new Scroller();

  /**
   * Incremented by the page once a connection attempt is over.
   *
   * The status line under the connect button is written when the attempt starts and nothing ever
   * wrote it again, so a connection that failed left the card reading "正在打开会话…" for the rest
   * of the app's life -- including while the user was looking at it, after the session page had
   * already closed itself and said why.
   *
   * A counter rather than the message: the reason lives on the session page, and this tab is not
   * the right place to restate a diagnosis it did not make. What it needs to know is only that the
   * attempt has ended, so the line can stop claiming it is still going.
   */
  @Param attemptRevision: number = 0;

  /**
   * Which listed devices the server says are reachable.
   *
   * Keyed by id rather than written into the rows, because the answer arrives separately and a flag
   * on each row would rebuild the whole list on every poll.
   *
   * This list used to show no presence at all, on the reasoning that it only knows what this device
   * has connected to. That is true of the store, but not of the answer: `queryOnlines` asks the
   * rendezvous server about any id, and the address book has used it all along. Two lists of the
   * same devices, one with dots and one without, read as two different kinds of list.
   */

  private onlineTimerId: number = -1;
  /** Re-reads the device ID until the core answers; see loadDeviceIdentity. */
  private idRetryTimer: number = -1;
  /** Removes this page's foreground/background listener. */
  private stopLifecycleWatch: () => void = () => {};
  /** The rename/note dialog, rebuilt per open so it captures the device being edited. */
  private editDialog: CustomDialogController | null = null;
  private editTargetId: string = '';
  private editIsNote: boolean = false;
  /**
   * The dialog's heading, hint and text.
   *
   * The text is page state rather than a component's: CustomContentDialog is itself a @CustomDialog
   * and belongs in the controller's builder (see Index.serverSettingsDialogController for what
   * nesting it inside a struct of our own does on a device), so the page owns what the field edits.
   */
  @Local private editTitle: ResourceStr = '';
  @Local private editHint: ResourceStr = '';
  @Local private editValue: string = '';

  aboutToAppear(): void {
    this.loadDeviceIdentity();
    this.loadHintState();
    this.loadPeers();
    this.lanTimerId = setInterval(() => {
      // Only read while the list is on screen: the core keeps discovering either way, and
      // re-reading a list nobody is looking at is wasted work.
      if (this.subTab === 1) {
        this.loadLanPeers();
      }
    }, 2000);
    // Presence: ask periodically; the answer comes back through the shared bus. The 15s is what
    // the server expects to be asked, and the bus decides how soon the reply is read.
    this.onlineTimerId = setInterval(() => {
      this.askWhoIsOnline();
    }, ONLINE_POLL_MS);
    EventBus.getInstance().subscribe(PRESENCE_OWNER, (event: string) => this.onBusEvent(event));
    this.stopLifecycleWatch = onAppLifecycleChange((active: boolean) => {
      this.setPollsActive(active);
    });
  }

  aboutToDisappear(): void {
    this.stopLifecycleWatch();
    this.stopLifecycleWatch = () => {};
    if (this.lanTimerId !== -1) {
      clearInterval(this.lanTimerId);
      this.lanTimerId = -1;
    }
    if (this.onlineTimerId !== -1) {
      clearInterval(this.onlineTimerId);
      this.onlineTimerId = -1;
    }
    EventBus.getInstance().unsubscribe(PRESENCE_OWNER);
    this.stopIdRetry();
  }

  /**
   * Stop the LAN and presence polls while the app is in the background.
   *
   * The core keeps scanning the LAN either way; these timers only read its answer. Presence is the
   * same: the server answer is pointless while nobody can see the list. On the way back one
   * immediate refresh makes the list current without waiting for the next interval.
   */
  private setPollsActive(active: boolean): void {
    if (active) {
      if (this.lanTimerId === -1) {
        this.lanTimerId = setInterval(() => {
          if (this.subTab === 1) {
            this.loadLanPeers();
          }
        }, 2000);
      }
      if (this.onlineTimerId === -1) {
        this.onlineTimerId = setInterval(() => {
          this.askWhoIsOnline();
        }, ONLINE_POLL_MS);
      }
      if (this.myId.length === 0) {
        this.loadDeviceIdentity();
      }
      this.askWhoIsOnline();
    } else {
      if (this.lanTimerId !== -1) {
        clearInterval(this.lanTimerId);
        this.lanTimerId = -1;
      }
      if (this.onlineTimerId !== -1) {
        clearInterval(this.onlineTimerId);
        this.onlineTimerId = -1;
      }
      this.stopIdRetry();
    }
  }

  /** Ask the server which of the listed devices are up. The answer arrives as an event. */
  private askWhoIsOnline(): void {
    const ids: string[] = [];
    for (const device of this.recentDevices) {
      const key = this.peerKey(device.id);
      if (key.length > 0) {
        ids.push(key);
      }
    }
    if (ids.length === 0) {
      return;
    }
    try {
      queryOnlines(ids);
    } catch (e) {
      // Presence is an addition to the list, not a requirement: a failure here leaves the rows
      // without a dot rather than breaking the page.
      AppLog.w(TAG, 'presence query failed: %{public}s', messageOf(e));
    }
  }

  /**
   * Take the presence answer off the queue.
   *
  /**
   * Take the presence answer, and only that.
   *
   * Returns whether the event was taken; everything else moves on to the next subscriber. The
   * queue hand-off this used to need (mayDrainEvents) went away with the per-page polling.
   */
  /**
   * Take the presence answer, and keep the part that is this list's.
   *
   * Returns false so the address book, which shares the screen and asks about its own devices, also
   * sees it. Taking it would leave whichever list ran second with no presence at all -- and the
   * answer names no asker, so only the ids tell the two apart.
   */
  private onBusEvent(event: string): boolean {
    if (event.indexOf('callback_query_onlines') < 0) {
      return false;
    }
    try {
      const parsed = JSON.parse(event) as PresenceEvent;
      // Into the shared store, not into this instance's state: the page that receives the answer is
      // not necessarily the page on screen, and the one on screen kept its grey dots because its own
      // state was never written. See common/Presence.ets.
      presence().apply(splitIds(parsed.onlines), splitIds(parsed.offlines));
    } catch (e) {
      AppLog.w(TAG, 'could not read presence: %{public}s', messageOf(e));
    }
    return false;
  }

  private loadLanPeers(): void {
    try {
      this.lanPeers = getLanPeerList();
    } catch (e) {
      AppLog.w(TAG, 'could not read LAN peers: %{public}s', messageOf(e));
    }
  }

  @Monitor('peersRevision')
  onPeersChanged(monitor: IMonitor): void {
    this.loadPeers();
  }

  /**
   * A connection attempt has ended; stop saying it is in progress.
   *
   * Only the in-progress line is cleared. If the card is showing an error of its own -- an invalid
   * id, the user's own id -- that is still true and stays.
   */
  @Monitor('attemptRevision')
  onAttemptFinished(monitor: IMonitor): void {
    // A flag rather than comparing the text: `$r(...)` builds a fresh object on every call, so an
    // identity test against the resource would always answer "no". What is being tracked is not
    // which message is showing but whether one is still claiming the attempt is under way.
    if (this.connecting) {
      this.connecting = false;
      this.connectionStatus = $r('app.string.status_ready');
      this.statusShown = false;
    }
  }

  /**
   * Read this device's identity from the core.
   *
   * The core reports an empty string before it has been initialised, which is a normal
   * "not ready yet" state rather than an error, so the UI shows a placeholder instead of
   * inventing a value.
   *
   * Guarded because this runs from aboutToAppear. A throwing bridge call here is what took the
   * app down when the native module failed to load -- the failure surfaced as a crash at this
   * exact line rather than as a missing id, so a blank id is the better outcome.
   *
   * The one-time password also comes from the core, which is what generates and rotates it.
   * It used to be read from a preferences key that nothing ever wrote, so the field could only
   * ever show its placeholder.
   */
  private loadDeviceIdentity(): void {
    try {
      this.myId = getMyId();
    } catch (e) {
      AppLog.w(TAG, 'device identity unavailable: %{public}s', messageOf(e));
      this.myId = '';
    }
    // The core answers this correctly only once it has finished starting, and it is read from
    // aboutToAppear -- on a cold start that is before it is ready, and this used to be the only
    // read there was, so the ID stayed empty for the life of the page. Retried on the LAN timer's
    // cadence, and stopped as soon as there is an answer.
    if (this.myId.length === 0 && this.idRetryTimer === -1) {
      this.idRetryTimer = setInterval(() => {
        let id = '';
        try {
          id = getMyId();
        } catch (e) {
          // Still not up; the next tick tries again.
        }
        if (id.length > 0) {
          this.myId = id;
          this.stopIdRetry();
        }
      }, ID_RETRY_MS);
    }
  }

  /** Stop asking for the ID once it has arrived, or when the page goes away. */
  private stopIdRetry(): void {
    if (this.idRetryTimer !== -1) {
      clearInterval(this.idRetryTimer);
      this.idRetryTimer = -1;
    }
  }

  /**
   * A resource string as plain text.
   *
   * ChipGroup's labels are typed `string` -- its LabelOptions carries only `text` -- so the
   * resource has to be resolved before it is handed over. Without this the choices would have to be
   * written as literals, which is how they would stay Chinese under the English qualifier.
   */
  private label(res: Resource): string {
    const context: common.Context | undefined = this.getUIContext().getHostContext();
    if (context === undefined) {
      return '';
    }
    try {
      return context.resourceManager.getStringSync(res.id);
    } catch (e) {
      // Reached from build(), so a missing resource must leave a nameless choice rather than take
      // the tab down with it.
      AppLog.w(TAG, 'could not read a resource label: %{public}s', messageOf(e));
      return '';
    }
  }

  /** The sub-tab choices, in the order `subTab` indexes them. */
  private peerSubTabs(): ChipGroupItemOptions[] {
    return [
      { label: { text: this.label($r('app.string.peers_recent')) } } as ChipGroupItemOptions,
      { label: { text: this.label($r('app.string.peers_lan')) } } as ChipGroupItemOptions
    ];
  }

  /**
   * Switch the list below the choices.
   *
   * The LAN list is read immediately rather than waiting for the timer, so switching to it shows
   * what the core already knows instead of an empty list for two seconds.
   */
  private selectSubTab(index: number): void {
    this.subTab = index;
    if (index === 1) {
      this.loadLanPeers();
    }
  }

  /**
   * The peers this device has connected to, most recent first.
   *
   * The order comes from this device's own store, which timestamps each connection; the DETAILS
   * come from the core, which learns a peer's name and platform when it connects to it.
   *
   * Both are needed and neither alone is enough. This store is written when a connection STARTS,
   * so all it can know is the id the user typed -- it was storing that id as the peer's hostname,
   * which is why the recent list showed a number where the address book showed a name. The core
   * fills its own record in from the peer's hello, but it does not say which of them was used
   * last. Read together, the order is right and the names are right.
   */
  /**
   * Whether the first read has come back.
   *
   * Until it does the list is not empty, it is unknown -- and the empty state says "暂无最近设备",
   * which is a claim about the user's history that has not been read yet. It was shown for the first
   * frame of every visit, then replaced.
   */
  @Local private peersLoaded: boolean = false;

  /**
   * Whether the first-run hint is still to be shown.
   *
   * False until the store answers: the card explains a page the user has never seen, and flashing it
   * for one frame in front of everyone who has dismissed it is worse than showing it a frame late to
   * someone who has not.
   */
  @Local private hintVisible: boolean = false;

  /**
   * The recent list, split by how long ago each device was used.
   *
   * A flat list sorted by time is fine until it is long enough that "the machine I used this
   * morning" and "the one from last month" look the same. Days are calendar dates, not 24-hour
   * spans: something used at 23:00 is "yesterday" when opened at 01:00, which is how a user thinks
   * about it.
   */
  private recentSections(): RecentSection[] {
    const startOfToday = new Date();
    startOfToday.setHours(0, 0, 0, 0);
    const todayFrom = startOfToday.getTime();
    const yesterdayFrom = todayFrom - ONE_DAY_MS;
    const today: StoredPeer[] = [];
    const yesterday: StoredPeer[] = [];
    const earlier: StoredPeer[] = [];
    for (const device of this.recentDevices) {
      // A record written before the time was kept has none; "earlier" is the honest place for it.
      const at = device.lastConnectedTime > 0 ? device.lastConnectedTime : 0;
      if (at >= todayFrom) {
        today.push(device);
      } else if (at >= yesterdayFrom) {
        yesterday.push(device);
      } else {
        earlier.push(device);
      }
    }
    const out: RecentSection[] = [];
    if (today.length > 0) {
      out.push({ key: 'today', title: $r('app.string.peers_group_today'), devices: today });
    }
    if (yesterday.length > 0) {
      out.push({ key: 'yesterday', title: $r('app.string.peers_group_yesterday'),
        devices: yesterday });
    }
    if (earlier.length > 0) {
      out.push({ key: 'earlier', title: $r('app.string.peers_group_earlier'), devices: earlier });
    }
    // One section needs no heading: it would be a label saying what the list already is.
    if (out.length === 1) {
      out[0].title = '';
    }
    return out;
  }

  /** Read the hint's own flag; see homeHintShown. */
  private loadHintState(): void {
    ConfigManager.getInstance().homeHintShown().then((seen: boolean) => {
      this.hintVisible = !seen;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not read the hint flag: %{public}s', messageOf(e));
    });
  }

  /** Put the hint away for good. */
  private dismissHint(): void {
    this.hintVisible = false;
    ConfigManager.getInstance().markHomeHintShown().catch((e: Object) => {
      AppLog.w(TAG, 'could not store the hint flag: %{public}s', messageOf(e));
    });
  }

  private loadPeers(): void {
    // Guarded like DevicesTab's identical call: this runs from aboutToAppear, and an
    // unhandled rejection on a startup path takes the process down.
    ConfigManager.getInstance().getRecentPeers().then((peers: StoredPeer[]) => {
      this.addressBook = this.loadBook();
      this.recentDevices = this.withCoreDetails(peers);
      // Ask about these devices as soon as there are any. The poll alone left the list showing
      // every row offline for the first 15 seconds of the page's life -- which is what the user sees
      // on entering the tab, and is exactly the wrong thing to show first.
      this.askWhoIsOnline();
      this.peersLoaded = true;
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not load recent peers: %{public}s', messageOf(e));
      // Marked loaded anyway: a store that will not open leaves a list that will not fill, and a
      // spinner that never stops is worse than the empty state it replaced.
      this.peersLoaded = true;
    });
  }

  /** The account's book, or an empty one when it cannot be read. */
  private loadBook(): AddressBook {
    try {
      return loadAddressBook();
    } catch (e) {
      AppLog.w(TAG, 'address book unreadable: %{public}s', messageOf(e));
      return {};
    }
  }

  /** The recent list, with each peer's name and platform filled in from the core's own record. */
  private withCoreDetails(peers: StoredPeer[]): StoredPeer[] {
    let known: StoredPeerInfo[] = [];
    try {
      known = loadStoredPeers(peers.map((p: StoredPeer): string => this.peerKey(p.id)));
    } catch (e) {
      // A core that cannot answer leaves the list as it was rather than emptying it.
      return peers;
    }
    const byId = new Map<string, StoredPeerInfo>();
    for (const info of known) {
      if (info.id !== undefined) {
        byId.set(this.peerKey(info.id), info);
      }
    }
    // One row per device, keeping the newest entry for each id.
    //
    // The store keys on the id string, and that string changed shape once: it used to be written
    // grouped ("174 361 862 1") and is now the bare id. Both a grouped and an ungrouped record for
    // the same machine therefore exist, and mapping the list straight through drew it twice. The
    // list is already newest-first, so the first record kept is the one that was used last.
    const seen = new Set<string>();
    const unique: StoredPeer[] = [];
    for (const p of peers) {
      const key = this.peerKey(p.id);
      if (seen.has(key)) {
        continue;
      }
      seen.add(key);
      unique.push(p);
    }
    return unique.map((p: StoredPeer): StoredPeer => {
      const info = byId.get(this.peerKey(p.id));
      if (info === undefined) {
        return p;
      }
      return {
        id: p.id,
        username: info.username ?? p.username,
        hostname: (info.hostname ?? '').length > 0 ? (info.hostname as string) : p.hostname,
        alias: (info.alias ?? '').length > 0 ? (info.alias as string) : p.alias,
        platform: (info.platform ?? '').length > 0 ? (info.platform as string) : p.platform,
        lastConnectedTime: p.lastConnectedTime
      };
    });
  }

  /** The core's ids are bare; the ones shown here are grouped in threes. */
  private peerKey(id: string): string {
    return id.replace(/\s+/g, '');
  }

  /**
   * Validate the entered id and hand it to the page.
   *
   * The "connecting" line is shown only while this synchronous step is running, and the actual
   * outcome is unknown to this component, so the strip says what it knows: the request has been
   * passed on. It previously stayed on "正在连接…" forever after the first attempt -- including
   * after the password prompt was cancelled -- because nothing ever wrote it back.
   *
   * isConnecting was removed with it: it was set true and false in the same synchronous block,
   * so it could never be observed true and the button it gated never actually disabled.
   */
  /**
   * Read a peer ID from a code.
   *
   * The ID is what the other side puts on screen, and typing nine digits off a monitor is both slow
   * and easy to get wrong. The code carries the bare digits -- see the QR sheet the local ID is
   * shown as -- so whatever is scanned is stripped of spaces and kept as the field's value.
   */
  private scanId(): void {
    this.scanning = true;
    try {
      // The promise form: the callback form takes an AsyncCallback, which is (err, data) and not
      // the (result) shape this used to be written as.
      scanBarcode.startScanForResult(getContext(this) as common.Context, {
        scanTypes: [scanCore.ScanType.ALL],
        enableMultiMode: false,
        enableAlbum: true
      }).then((result: scanBarcode.ScanResult) => {
        this.scanning = false;
        const digits = (result.originalValue ?? '').replace(/\s+/g, '');
        if (digits.length > 0) {
          this.remoteIdInput = digits;
        }
      }).catch((e: Object) => {
        this.scanning = false;
        // A cancelled scan lands here too, which is not an error worth reporting.
        AppLog.i(TAG, 'scan finished without a result: %{public}s', messageOf(e));
      });
    } catch (e) {
      this.scanning = false;
      AppLog.w(TAG, 'no scanner on this device: %{public}s', messageOf(e));
    }
  }

  private submit(): void {
    const raw = idKey(this.remoteIdInput);
    // Digits only, not merely non-empty. A rendezvous id is numeric, and anything else -- a
    // hostname pasted into the wrong field, a half-deleted id -- used to be dialled as-is, so the
    // user waited on a connection that could never resolve instead of being told to fix the field.
    if (!isConnectableId(this.remoteIdInput)) {
      this.connectionStatus = $r('app.string.error_invalid_id');
      this.statusShown = true;
      record('connect', 'refused: not a usable id');
      this.connecting = false;
      return;
    }
    if (raw === idKey(this.myId)) {
      this.connectionStatus = $r('app.string.error_self_id');
      this.statusShown = true;
      this.connecting = false;
      return;
    }
    this.connectionStatus = $r('app.string.session_request_sent');
    this.statusShown = true;
    record('connect', 'requesting a session');
    this.connecting = true;
    // The bare id, not the field's contents: the field is for typing, and every consumer below
    // keys on the canonical form.
    this.onConnect(raw);
  }

  build() {
    // A List of ListItemGroups in the platform's card style, the same arrangement the settings
    // page uses: a heading row of its own, then the card. The heading is deliberately NOT the
    // group's `header` -- the card surface is painted on the group node and a group's bounds
    // include its header, which draws the heading inside the card.
    //
    // This replaced a hand-built SectionCard (Column + padding + background + radius). What the
    // platform brings is the card's own elevation, its press and focus states, and the row
    // dividers; what it takes away is three custom components' worth of layout that had to be kept
    // consistent by hand.

    List({ space: LIST_GAP, scroller: this.scroller }) {
      // The large title is drawn over the list. This blank keeps the first card below it at rest
      // and scrolls away with the first swipe, so hiding the title does not leave its space behind.
      ListItem() {
        Row().height(TITLE_BAR_HEIGHT_FULL).width('100%')
      }

      // How to use the page, once, above the field it talks about.
      if (this.hintVisible) {
        ListItem() {
          this.buildHintCard()
        }
      }

      ListItem() {
        this.connectHeader()
      }
      // Not ListItemGroup(CARD): that style insets its own surface on a wide window, which made this
      // card narrower than the hint card directly above it. It draws its own card surface instead.
      ListItem() {
        this.buildConnectCard()
      }

      this.buildPeerListItems()
    }
    .width('100%')
    .scrollBar(BarState.Off)
    // Let rows draw under the transparent title bar, as the official dynamic-hide sample does.
    .clip(false)
    // Room for the floating tab bar below, inside the list so the cards keep scrolling under it.
    .contentEndOffset(this.contentBottomInset)
    .bindSheet(this.peerSheetOpen, this.buildPeerActionSheet(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      preferType: SheetType.POPUP,
      showClose: true,
      onDisappear: () => {
        this.peerSheetOpen = false;
        const action = this.pendingPeerAction;
        this.pendingPeerAction = null;
        if (action !== null) {
          action();
        }
      }
    })
  }

  /**
   * The first-run hint: what this page is for, and how a connection starts.
   *
   * Shown once. A session begins by typing nine digits that only the other machine can tell you,
   * which is not something an empty box explains; the same sentence in a settings page would be read
   * by nobody.
   */
  @Builder
  private buildHintCard() {
    Column({ space: $r('app.float.space_sm') }) {
      Row({ space: $r('app.float.space_md') }) {
        SymbolGlyph($r('sys.symbol.lightbulb'))
          .fontSize($r('app.float.font_title'))
          .fontColor([$r('app.color.brand_text')])

        Text($r('app.string.home_hint_title'))
          .fontSize($r('app.float.font_body'))
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.text_title'))
          .layoutWeight(1)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      Text($r('app.string.home_hint_body'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')

      // A labelled dismissal, not a bare cross in the corner: a 12vp icon is a target thumbs miss,
      // and the label is also what makes the control findable in a screenshot.
      Button($r('app.string.home_hint_dismiss'))
        .height($r('app.float.control_height'))
        .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.brand_text'))
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius($r('app.float.radius_control'))
        .onClick(() => {
          this.dismissHint();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding($r('app.float.space_md'))
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_card'))
  }

  /**
   * A section heading, above its card rather than inside it.
   *
   * The same type as the settings page and the address book: a heading is a label for the card under
   * it, not a second title. This page had it at body size in title colour, so 控制远程设备 read as
   * loudly as the page's own heading, and the three tabs disagreed about what a section looked like.
   */
  @Builder
  private sectionHeader(title: ResourceStr) {
    Text(title)
      .fontSize($r('app.float.font_caption'))
      .fontColor($r('app.color.text_secondary'))
      .width('100%')
      .padding({ left: $r('app.float.space_xs'), top: $r('app.float.space_sm'),
        bottom: $r('app.float.space_xs') })
  }

  /**
   * The connect section's heading, with a small file-transfer link at the right.
   *
   * It used to be a full-width button under "连接" and dominated the first screen. The same
   * action is still one tap away for an ID typed here, without competing with the primary button.
   */
  @Builder
  private connectHeader() {
    Column({ space: $r('app.float.space_xxs') }) {
      Text($r('app.string.home_connect_title'))
        .fontSize($r('app.float.font_subtitle'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_title'))
        .width('100%')
      Text($r('app.string.home_connect_hint'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: $r('app.float.space_xs'), right: $r('app.float.space_xs'),
      top: $r('app.float.space_sm'), bottom: $r('app.float.space_xs') })
  }


  @Builder
  private buildConnectCard() {
    Column({ space: $r('app.float.space_md') }) {
      // The raw digits are kept in state and formatting is applied only for display of the
      // local id and at submission. Reformatting on every keystroke -- which is what putting
      // formatId() in onChange did -- rewrites the field the user is typing into, moves the
      // caret to the end, and can disagree with the numeric input filter about the contents.
      // A dropped or transposed digit here means connecting to a different machine.
      //
      // The field and the scan control share one surface. Two separate grey boxes read as two
      // unrelated fields; one hairline container reads as "type or scan" for the same value.
      Row() {
        TextInput({ placeholder: $r('app.string.home_id_placeholder'), text: this.remoteIdInput })
          .type(InputType.Number)
          .layoutWeight(1)
          .height($r('app.float.field_height'))
          .fontSize($r('app.float.font_body'))
          .backgroundColor(Color.Transparent)
          .placeholderColor($r('app.color.text_hint'))
          .accessibilityText($r('app.string.home_id_placeholder'))
          .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_xs') })
          .onChange((value: string) => {
            this.remoteIdInput = value.replace(/\s+/g, '');
          })
          .onSubmit(() => {
            this.submit();
          })
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          SymbolGlyph($r('sys.symbol.camera'))
            .fontSize($r('app.float.font_display'))
            .fontColor([$r('app.color.brand_text')])
        }
        .width($r('app.float.field_height'))
        .height($r('app.float.field_height'))
        .backgroundColor(Color.Transparent)
        .accessibilityText($r('app.string.home_scan'))
        .onClick(() => {
          this.scanId();
        })
      }
      .width('100%')
      .height($r('app.float.field_height'))
      .backgroundColor($r('app.color.bg_subtle'))
      .borderRadius($r('app.float.radius_control'))
      .border({ width: 1, color: $r('app.color.border_subtle') })
      .clip(true)

      // One primary and one secondary action in a single row. File transfer used to be a small
      // text link beside the section heading, which was easy to miss and not aligned with any
      // control; here it reads as the second way to use this device.
      Row({ space: $r('app.float.space_sm') }) {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: $r('app.float.space_xs') }) {
            SymbolGlyph($r('sys.symbol.link'))
              .fontSize($r('app.float.font_body'))
              .fontColor([this.remoteIdInput.length > 0
                ? $r('app.color.on_brand') : $r('app.color.text_hint')])
            Text($r('app.string.home_connect'))
              .fontSize($r('app.float.font_body'))
              .fontWeight(FontWeight.Medium)
              .fontColor(this.remoteIdInput.length > 0
                ? $r('app.color.on_brand') : $r('app.color.text_hint'))
          }
        }
        .layoutWeight(1)
        .height($r('app.float.control_height'))
        .backgroundColor(this.remoteIdInput.length > 0
          ? $r('app.color.brand') : $r('app.color.bg_subtle'))
        .borderRadius($r('app.float.radius_control'))
        .enabled(this.remoteIdInput.length > 0)
        .onClick(() => {
          this.submit();
        })

        Button({ type: ButtonType.Normal, stateEffect: true }) {
          Row({ space: $r('app.float.space_xs') }) {
            SymbolGlyph($r('sys.symbol.folder'))
              .fontSize($r('app.float.font_body'))
              .fontColor([this.remoteIdInput.length > 0
                ? $r('app.color.brand_text') : $r('app.color.text_hint')])
            Text($r('app.string.home_file_transfer'))
              .fontSize($r('app.float.font_body'))
              .fontColor(this.remoteIdInput.length > 0
                ? $r('app.color.brand_text') : $r('app.color.text_hint'))
          }
        }
        .height($r('app.float.control_height'))
        .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md') })
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius($r('app.float.radius_control'))
        .enabled(this.remoteIdInput.length > 0)
        .onClick(() => {
          if (this.remoteIdInput.length > 0) {
            this.onFileTransfer(this.remoteIdInput);
          }
        })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.statusShown) {
        Row() {
          Text(this.connectionStatus)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .accessibilityGroup(true)
        .padding({
          left: $r('app.float.space_md'), right: $r('app.float.space_md'),
          top: $r('app.float.space_sm'), bottom: $r('app.float.space_sm')
        })
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius($r('app.float.radius_control'))
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding($r('app.float.space_lg'))
    .backgroundColor($r('app.color.bg_card'))
    .borderRadius($r('app.float.radius_card'))
  }

  /**
   * The filters and the list rows.
   *
   * Rows are top-level ListItems now: ArkUI's swipeAction only works on a ListItem that is a direct
   * child of the List. The old Column wrapper made this list structurally different from the
   * address book and was why the recent list could not be swiped.
   */
  @Builder
  private buildPeerListItems() {
    ListItem() {
      Row({ space: $r('app.float.space_sm') }) {
        ChipGroup({
          items: this.peerSubTabs(),
          selectedIndexes: [this.subTab],
          onChange: (indexes: Array<number>) => {
            if (indexes.length > 0) {
              this.selectSubTab(indexes[0]);
            }
          }
        })
          .layoutWeight(1)

        if (this.subTab === 0 && this.recentDevices.length > 0) {
          Text($r('app.string.peers_recent_clear'))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .padding({
              left: $r('app.float.space_sm'), right: $r('app.float.space_sm'),
              top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs')
            })
            .borderRadius($r('app.float.radius_control'))
            .backgroundColor($r('app.color.bg_subtle'))
            .accessibilityText($r('app.string.peers_recent_clear'))
            .onClick(() => {
              this.confirmClearRecent();
            })
        }
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }

    if (this.subTab === 0) {
      if (!this.peersLoaded) {
        ListItem() {
          this.buildLoadingRow()
        }
      } else if (this.recentDevices.length === 0) {
        ListItem() {
          this.buildEmptyState($r('sys.symbol.clock'), $r('app.string.peers_recent_empty'),
            $r('app.string.peers_recent_empty_hint'), $r('app.media.ill_empty_connect'))
        }
      } else {
        ForEach(this.recentSections(), (section: RecentSection) => {
          if (section.title !== '') {
            ListItem() {
              Text(section.title)
                .fontSize($r('app.float.font_caption'))
                .fontColor($r('app.color.text_secondary'))
                .width('100%')
                .padding({
                  left: $r('app.float.space_xs'), top: $r('app.float.space_sm'),
                  bottom: $r('app.float.space_xs')
                })
            }
          }
          ForEach(section.devices, (device: StoredPeer) => {
            ListItem() {
              this.buildPeerRow(device)
            }
            .swipeAction({ end: this.buildPeerSwipeActions(device) })
          }, (device: StoredPeer) => device.id
            + (presence().isOnline(idKey(device.id)) ? ':on' : ':off')
            + ':' + presence().revision.toString())
        }, (section: RecentSection) => section.key
          + ':' + section.devices.length.toString()
          + ':' + presence().revision.toString())
      }
    } else if (this.lanPeers.length === 0) {
      ListItem() {
        this.buildLanEmptyState()
      }
    } else {
      ForEach(this.lanPeers, (peer: LanPeer) => {
        ListItem() {
          this.buildLanPeerRow(peer)
        }
      }, (peer: LanPeer) => peer.id)
    }
  }

  /**
   * A device connected to before.
   *
   * The same card the address book uses, because this is the same thing: a device, with the
   * platform it runs, its name, its id and whether it can be reached. It was a plain two-line list
   * card, so the same machine looked like two different objects depending on which tab it was seen
   * from.
   *
   * The name is looked up in the account's address book as well, not only in this device's own
   * record of the connection. A connection is stored the moment it starts, so all it knows is the
   * id that was typed; the account is what knows the user's own name for the machine. Without the
   * book lookup the same device read "174 361 862 1" here and "大兴笔记本Aras2026" one tab away.
   *
   * Presence is not shown: this list comes from what this device has connected to, and nothing in
   * it says whether the peer is up. The address book gets that from the account's server.
   */
  @Builder
  private buildPeerRow(device: StoredPeer) {
    PeerCard({
      title: this.titleOf(device),
      subtitle: this.subtitleOf(device),
      idText: formatId(device.id),
      platform: this.platformOf(device),
      // Presence, as the address book shows it. This list knows the same devices and can ask the
      // same server; leaving the dot off made it look like a different kind of list.
      online: presence().isOnline(idKey(device.id)),
      hasPassword: this.hasPassword(idKey(device.id)),
      menuItems: this.peerMenu(idKey(device.id)),
      onConnect: () => {
        this.openPeerSheetForDevice(device);
      }
    })
  }

  /** The two swipe actions: rename and remove, with visible labels like the address book. */
  @Builder
  private buildPeerSwipeActions(device: StoredPeer) {
    Row({ space: $r('app.float.space_sm') }) {
      this.buildSwipeButton($r('app.string.peer_rename'), $r('sys.symbol.square_and_pencil'),
        $r('app.color.brand'), () => {
          this.onRename(idKey(device.id));
        })
      this.buildSwipeButton($r('app.string.peer_remove'), $r('sys.symbol.xmark'),
        $r('app.color.danger'), () => {
          this.confirmRemove(idKey(device.id));
        })
    }
    .height('100%')
    .padding({ left: $r('app.float.space_sm') })
  }

  @Builder
  private buildSwipeButton(label: Resource, icon: Resource, color: Resource,
                           action: () => void) {
    Column({ space: $r('app.float.space_xxs') }) {
      SymbolGlyph(icon)
        .fontSize($r('app.float.font_body'))
        .fontColor([$r('app.color.on_brand')])
      Text(label)
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.on_brand'))
        .maxLines(1)
    }
    .width(SWIPE_ACTION_WIDTH)
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor(color)
    .borderRadius($r('app.float.radius_control'))
    .accessibilityText(label)
    .onClick(() => {
      action();
    })
  }

  private openPeerSheetForDevice(device: StoredPeer): void {
    const id = idKey(device.id);
    this.peerSheet = {
      id: id,
      title: this.titleOf(device),
      subtitle: this.subtitleOf(device),
      platform: this.platformOf(device),
      online: presence().isOnline(id),
      showPresence: true,
      hasPassword: this.hasPassword(id),
      showManagement: true
    };
    this.peerSheetOpen = true;
  }

  private openPeerSheetForLan(peer: LanPeer): void {
    this.peerSheet = {
      id: idKey(peer.id),
      title: peer.hostname.length > 0 ? peer.hostname : peer.id,
      subtitle: peer.platform,
      platform: peer.platform,
      online: true,
      showPresence: true,
      hasPassword: false,
      showManagement: false
    };
    this.peerSheetOpen = true;
  }

  private dismissPeerSheetThen(action: () => void): void {
    this.pendingPeerAction = action;
    this.peerSheetOpen = false;
  }

  @Builder
  private buildPeerActionSheet() {
    if (this.peerSheet !== null) {
      PeerActionSheet({
        title: this.peerSheet.title,
        subtitle: this.peerSheet.subtitle,
        idText: formatId(this.peerSheet.id),
        platform: this.peerSheet.platform,
        online: this.peerSheet.online,
        showPresence: this.peerSheet.showPresence,
        hasPassword: this.peerSheet.hasPassword,
        showManagement: this.peerSheet.showManagement,
        onConnect: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
              this.remoteIdInput = this.peerSheet.id;
              this.onConnect(this.peerSheet.id);
            }
          });
        },
        onFileTransfer: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
              this.onFileTransfer(this.peerSheet.id);
            }
          });
        },
        onRename: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
              this.onRename(this.peerSheet.id);
            }
          });
        },
        onNote: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
              this.onNote(this.peerSheet.id);
            }
          });
        },
        onCopyId: () => {
          if (this.peerSheet !== null) {
            this.copyPeerId(this.peerSheet.id);
          }
        },
        onForgetPassword: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
              this.forgetPassword(this.peerSheet.id);
            }
          });
        },
        onRemove: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
              this.confirmRemove(this.peerSheet.id);
            }
          });
        }
      })
    }
  }

  /** Whether a password is held for this device, which the card marks with a key. */
  private hasPassword(id: string): boolean {
    try {
      return peerHasPassword(id);
    } catch (e) {
      return false;
    }
  }

  /**
   * The per-device actions.
   *
   * The same set the address book offers, because these are the same devices seen through a
   * different source: the one this device connected to, rather than the account's book. Which
   * entries apply depends on that difference -- renaming and noting write the core's own record,
   * which this list has; "add to the address book" only exists where there is an account book to
   * add to -- but a row that can be removed from one list and not the other was arbitrary.
   *
   * The id here is the bare key, not the row's own spelling, so every action addresses the same
   * record the presence answer does.
   */
  private peerMenu(id: string): MenuElement[] {
    const items: MenuElement[] = [];
    items.push({
      value: $r('app.string.peer_rename'),
      action: () => {
        this.onRename(id);
      }
    });
    items.push({
      value: $r('app.string.peer_note'),
      action: () => {
        this.onNote(id);
      }
    });
    items.push({
      value: $r('app.string.home_file_transfer'),
      action: () => {
        this.onFileTransfer(id);
      }
    });
    items.push({
      value: $r('app.string.peer_copy_id'),
      action: () => {
        this.copyPeerId(id);
      }
    });
    // Always offered, rather than only when the core reports a stored password.
    //
    // The core's answer is not the whole picture: this app keeps its own copy under a preferences
    // key and that is the one a session sends, so a device could hold a password while the core's
    // record said otherwise -- and then the only way to forget it was to remove the device. The
    // action clears both copies and says what it did, so the entry is honest either way.
    items.push({
      value: $r('app.string.peer_forget_password'),
      action: () => {
        this.forgetPassword(id);
      }
    });
    items.push({
      value: $r('app.string.peer_remove'),
      action: () => {
        this.confirmRemove(id);
      }
    });
    return items;
  }

  /** Put this device's id on the pasteboard so it can be handed to another machine. */
  private copyPeerId(id: string): void {
    ClipboardBridge.getInstance().setText(id).then((ok: boolean) => {
      promptAction.showToast({
        message: ok ? $r('app.string.peer_copy_id_done') : $r('app.string.peer_copy_id_failed')
      });
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not copy the peer id: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.peer_copy_id_failed') });
    });
  }

  /** Remove a recent device, after asking. Local only: this list has no server side. */
  private confirmRemove(id: string): void {
    AlertDialog.show({
      title: $r('app.string.peer_remove_confirm', this.titleOf(this.deviceById(id))),
      message: $r('app.string.peer_remove_recent_hint'),
      primaryButton: {
        value: $r('app.string.common_cancel'),
        action: () => {}
      },
      secondaryButton: {
        value: $r('app.string.peer_remove'),
        fontColor: $r('app.color.danger'),
        action: () => {
          try {
            // Both stores, as with forget: the core's peer record and this app's own password
            // entry. Leaving the latter behind means a later reconnect to the same id still skips
            // the password prompt -- for a device the user just removed.
            removePeer(id);
            ConfigManager.getInstance().removePeerPassword(id).catch((e: Object) => {
              AppLog.w(TAG, 'could not clear the saved password: %{public}s', messageOf(e));
            });
            this.recentDevices = this.recentDevices.filter(
              (d: StoredPeer): boolean => idKey(d.id) !== id);
          } catch (e) {
            AppLog.w(TAG, 'could not remove the peer: %{public}s', messageOf(e));
            return;
          }
          this.onPeerRemoved();
        }
      },
      cancel: () => {}
    });
  }

  /** Forget the saved password for a device. */
  private forgetPassword(id: string): void {
    // Both copies. The core holds one -- that is what the key glyph reports -- and this app keeps
    // its own under a preferences key, which is the one a session sends. Clearing only the app's
    // copy left the glyph showing a password that no longer existed.
    try {
      forgetPeerPassword(id);
    } catch (e) {
      AppLog.w(TAG, 'could not clear the core password: %{public}s', messageOf(e));
    }
    ConfigManager.getInstance().removePeerPassword(id).then(() => {
      this.recentDevices = this.withCoreDetails(this.recentDevices);
      // Said out loud: the only visible trace was the key glyph disappearing, which is easy to
      // miss on a list, and a "nothing happened" reading invites a second tap.
      promptAction.showToast({ message: $r('app.string.peer_password_forgotten') });
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not forget the password: %{public}s', messageOf(e));
    });
  }

  /** The row for an id, for the dialogs that name the device. */
  private deviceById(id: string): StoredPeer {
    for (const device of this.recentDevices) {
      if (idKey(device.id) === id) {
        return device;
      }
    }
    return { id: id, username: '', hostname: '', alias: '', platform: '', lastConnectedTime: 0 };
  }

  /**
   * Rename a device.
   *
   * The same dialog the address book opens, writing the same core record: an alias is the user's
   * own name for a machine, and which list they happened to be looking at when they set it should
   * not decide where it lives.
   */
  private onRename(id: string): void {
    this.openTextDialog($r('app.string.peer_rename'), this.titleOf(this.deviceById(id)),
      $r('app.string.peer_rename_hint'), false, id);
  }

  /** Write a note against a device, as the address book does. */
  private onNote(id: string): void {
    let initial = '';
    try {
      initial = readNote(id);
    } catch (e) {
      AppLog.w(TAG, 'could not read the note: %{public}s', messageOf(e));
    }
    this.openTextDialog($r('app.string.peer_note'), initial,
      $r('app.string.peer_note_hint'), true, id);
  }

  private openTextDialog(title: ResourceStr, initial: string, hint: ResourceStr,
                         isNote: boolean, id: string): void {
    this.editIsNote = isNote;
    this.editTargetId = id;
    this.editTitle = title;
    this.editHint = hint;
    this.editValue = initial;
    this.editDialog = new CustomDialogController({
      builder: CustomContentDialog({
        primaryTitle: this.editTitle,
        contentBuilder: () => {
          this.buildEditContent();
        },
        buttons: [
          {
            value: $r('app.string.common_cancel'),
            action: () => {
              this.closeEditDialog();
            }
          },
          {
            value: $r('app.string.common_confirm'),
            buttonStyle: ButtonStyleMode.EMPHASIZED,
            action: () => {
              this.saveEdit(this.editValue.trim());
              this.closeEditDialog();
            }
          }
        ]
      }),
      autoCancel: true,
      alignment: DialogAlignment.Center
    });
    this.editDialog.open();
  }

  private closeEditDialog(): void {
    if (this.editDialog) {
      this.editDialog.close();
    }
  }

  /** The single field, with the hint standing in as its placeholder. */
  @Builder
  private buildEditContent() {
    Column({ space: $r('app.float.space_tight') }) {
      TextInput({ text: this.editValue, placeholder: this.editHint })
        .width('100%')
        .height($r('app.float.field_height'))
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.input_placeholder'))
        .backgroundColor($r('app.color.input_bg'))
        .borderRadius($r('app.float.radius_control'))
        .onChange((v: string) => {
          this.editValue = v;
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  private saveEdit(value: string): void {
    try {
      if (this.editIsNote) {
        writeNote(this.editTargetId, value);
      } else {
        applyAlias(this.editTargetId, value);
      }
      this.loadPeers();
    } catch (e) {
      AppLog.w(TAG, 'could not save: %{public}s', messageOf(e));
    }
  }

  /**
   * What to call a device.
   *
   * The user's own name for it first, from either store; then the hostname; then the id. This is
   * the same order the address book uses, which is the point: one device, one name, whichever tab
   * it is seen from.
   */
  private titleOf(device: StoredPeer): string {
    const book = this.bookPeer(device.id);
    const alias = book?.alias ?? device.alias;
    if (alias.length > 0) {
      return alias;
    }
    const hostname = book?.hostname ?? device.hostname;
    if (hostname.length > 0) {
      return hostname;
    }
    return formatId(device.id);
  }

  /** The hostname line. The id is its own field on the card, so it is never truncated. */
  private subtitleOf(device: StoredPeer): string {
    const book = this.bookPeer(device.id);
    const hostname = book?.hostname ?? device.hostname;
    const title = this.titleOf(device);
    return hostname.length > 0 && hostname !== title ? hostname : '';
  }

  /** The platform, from whichever store knows it. */
  private platformOf(device: StoredPeer): string {
    return this.bookPeer(device.id)?.platform ?? device.platform;
  }

  /** A device's address-book entry, or undefined when the account does not hold it. */
  private bookPeer(id: string): AbPeer | undefined {
    const wanted = idKey(id);
    for (const entry of (this.addressBook.ab_entries ?? [])) {
      for (const peer of (entry.peers ?? [])) {
        if (idKey(peer.id ?? '') === wanted) {
          return peer;
        }
      }
    }
    return undefined;
  }

  /**
   * A peer found on the local network.
   *
   * The hostname is what distinguishes one entry from another here -- these peers have no alias,
   * and showing only the id would make two of them indistinguishable at a glance.
   *
   * Presence is shown, and is always on: a peer is in this list because it announced itself on the
   * network, so being here at all is the evidence.
   */
  @Builder
  private buildLanPeerRow(peer: LanPeer) {
    PeerCard({
      title: peer.hostname.length > 0 ? peer.hostname : peer.id,
      subtitle: peer.platform,
      // The LAN id is what the row is for; the platform is the note beside it.
      idText: formatId(peer.id),
      platform: peer.platform,
      online: true,
      onConnect: () => {
        this.openPeerSheetForLan(peer);
      }
    })
  }

  /**
   * Empty the recent list, after asking.
   *
   * Only this device's list: the address book is the account's, and a row here is a record of what
   * this device connected to. The dialog says so, because "清空" on a list of devices reads like it
   * might reach further than it does.
   */
  private confirmClearRecent(): void {
    AlertDialog.show({
      title: $r('app.string.peers_recent_clear'),
      message: $r('app.string.peers_recent_clear_confirm'),
      primaryButton: {
        value: $r('app.string.common_cancel'),
        action: () => {}
      },
      secondaryButton: {
        value: $r('app.string.common_confirm'),
        action: () => {
          ConfigManager.getInstance().clearRecentPeers().then(() => {
            record('connect', 'recent list cleared');
            this.recentDevices = [];
            promptAction.showToast({ message: $r('app.string.peers_recent_cleared') });
          }).catch((e: Object) => {
            AppLog.w(TAG, 'could not clear the recent list: %{public}s', messageOf(e));
          });
        }
      },
      cancel: () => {}
    });
  }

  /** One row saying the list is being read, in the place the empty state would take. */
  @Builder
  private buildLoadingRow() {
    Row({ space: $r('app.float.space_sm') }) {
      LoadingProgress()
        .width($r('app.float.icon_md'))
        .height($r('app.float.icon_md'))
        .color($r('app.color.text_secondary'))
      Text($r('app.string.peers_loading'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
    }
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .padding({ top: $r('app.float.space_xl'), bottom: $r('app.float.space_xl') })
  }

  @Builder
  private buildEmptyState(icon: Resource, primary: ResourceStr, hint: ResourceStr,
                          illustration?: Resource) {
    // Compact: this list already sits inside a section card, so a second card around the empty
    // state would be a card in a card. It used to be two bare lines with no symbol and no way out.
    EmptyState({ icon: icon, title: primary, hint: hint, compact: true,
      illustration: illustration })
  }

  /**
   * Nothing discovered on the network yet.
   *
   * Discovery is a timer in the core and the list re-reads it every couple of seconds, so this state
   * clears itself. It says "scanning" because that is true, and offers the refresh anyway for the
   * case the timer is what the user does not want to wait for -- an empty state that cannot be left
   * is the one that gets mistaken for a broken page.
   */
  @Builder
  private buildLanEmptyState() {
    EmptyState({
      icon: $r('sys.symbol.magnifyingglass'),
      title: $r('app.string.peers_lan_scanning'),
      hint: $r('app.string.peers_lan_hint'),
      compact: true
    }) {
      Button($r('app.string.home_refresh'))
        .height($r('app.float.control_height'))
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.brand_text'))
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius($r('app.float.radius_control'))
        .onClick(() => {
          this.loadLanPeers();
        })
    }
  }
}
