/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppLog } from '../common/AppLog';
import { AccessibilitySelectedType, Chip, ChipGroup, ChipSize,
  CustomContentDialog, SymbolGlyphModifier, promptAction } from '@kit.ArkUI';
import { PeerActionSheet } from './PeerActionSheet';
import {
  loadAddressBook, loadFavouritePeerIds, loadStoredPeers, queryOnlines,
  removePeer, storeFavouritePeerIds, forgetPeerPassword,
  peerHasPassword, AddressBook, AbEntry, AbPeer, StoredPeerInfo
} from '../platform/RustDeskBridge';
import { syncAddressBook, deleteAddressBookPeers } from '../platform/AccountService';
import { ConfigManager } from '../platform/ConfigStorage';
import { EventBus } from '../common/event-bus';
import { presence } from '../common/Presence';
import { applyAlias, readNote, writeNote } from '../common/PeerNotes';
import { PeerCard, derivedTagColor } from './PeerCard';
import { EmptyState } from './ui/EmptyState';
import { bookDisplayName } from '../common/BookNames';
import { formatId, idKey } from '../common/PeerId';
import { onAppLifecycleChange } from '../common/AppLifecycle';
import { ClipboardBridge } from '../platform/ClipboardBridge';
import { TITLE_BAR_HEIGHT_FULL, SWIPE_ACTION_WIDTH } from '../common/NavigationMetrics';

const DOMAIN = 0x0000;
const EVENT_OWNER = 'address-book';
const TAG = 'RustDeskAddressBook';

/**
 * The focus key of this page's search field.
 *
 * Exported because the field and the control that summons it live in different components: the
 * field is here, and the magnifier is an action in the page's title bar. The key is the only thing
 * they share.
 */
export const ADDRESS_BOOK_SEARCH_KEY = 'addressBookSearch';

/** How often the server is asked which peers are online. */
const ONLINE_POLL_MS = 15000;

/**
 * The gap between device cards.
 *
 * Set on each ListItemGroup rather than on the List: `List({ space })` separates only the items
 * sitting directly in the list, so with every device inside a group it had no effect at all and
 * the cards rendered flush against each other as one continuous white block.
 */
const ROW_GAP = 12;

/** One device, flattened from whichever source it came from. */
interface PeerRow {
  id: string;
  /** The line to show: an alias if the user set one, else the device name, else the id. */
  title: string;
  /** The device name, shown under the title when the title is an alias. */
  hostname: string;
  /** The peer's platform, for the icon. */
  platform: string;
  /** Whether a password is held for this device. */
  hasPassword: boolean;
  /** The tag names this device carries, shown as coloured dots. */
  tags: string[];
  /** Which address book the device came from, by index into the book list. */
  book: number;
  /**
   * Which list this row was read from.
   *
   * Removing means different things by source, exactly as in the desktop client: a device in the
   * account's book is deleted from the server, one that is only a favourite loses the favourite
   * mark, and one that is only "recent" is forgotten locally. Getting this wrong either fails
   * silently or deletes more than the row that was tapped.
   */
  source: number;
}

/** Where a row came from. See PeerRow.source. */
const PEER_SOURCE_BOOK = 0;
const PEER_SOURCE_FAVOURITE = 1;
const PEER_SOURCE_RECENT = 2;

/** One address book, and the devices in it. */
interface PeerGroup {
  name: string;
  peers: PeerRow[];
}

const TAB_ADDRESS_BOOK = 0;
const TAB_FAVOURITES = 1;
const TAB_RECENT = 2;

/**
 * The address book, favourites and recent devices.
 *
 * All three are read from the core, which is where the account syncs into and where every alias,
 * note, remembered password and favourite lives.
 *
 * A row carries what the original client's card carries, because those are what a user picks a
 * device by: an icon for the platform, the device's name -- the user's own name for it when they
 * have set one -- its id, and whether it is reachable right now.
 */
/**
 * One applied filter, as the chip that shows it and the thing it is.
 *
 * The index means a book index or a tag index depending on the kind, which is why the kind is
 * carried rather than inferred.
 */
interface AppliedFilter {
  kind: string;
  index: number;
  label: ResourceStr;
}

const FILTER_BOOK = 'book';
const FILTER_TAG = 'tag';

// Migrated from V1 state management to V2 (see DEV_STANDARD.md 7.5): @Component → @ComponentV2,
// @State → @Local, @Prop → @Param, @Watch → @Monitor, and the four @Link members → @Param plus an
// @Event that hands the new value back to the page. The page above is still V1 and owns the state.
@ComponentV2
export struct AddressBookTab {
  /**
   * Incremented by the page whenever the stored book changes.
   *
   * A @Param watched through @Monitor rather than a @Prop with @Watch: this is the V1 → V2
   * migration, and V2 reports a change to a decorated method instead of naming one in the
   * decorator on the variable.
   */
  @Param peersRevision: number = 0;

  /**
   * How much room to leave at the end of the list for the floating bar.
   *
   * Supplied by the page because it depends on the layout band: the bar is taller at the bottom of
   * a phone than it is on the side of a tablet. It is applied as a list content offset rather than
   * as padding on the container, so the list still runs to the screen edge and its content passes
   * under the bar.
   */
  @Param contentBottomInset: number = 104;

  /**
   * The page's scroller, so the title bar can follow this list.
   *
   * A @Param, and no longer the plain member it was: V2 does not let the page initialize a plain
   * member (10905324), and a @Prop would copy the handle while a @Param hands over the page's own
   * object. It is a handle the page owns, not a value this component reacts to. The title bar
   * collapses according to how far its bound list has moved, and this list is the one on screen
   * when the address book tab is showing.
   */
  @Param bookScroller: Scroller = new Scroller();

  /**
   * Called when the user asks to connect to `targetId`.
   *
   * An @Event rather than the plain member it was: V2 does not let the page initialize a plain
   * member, and a callback the page supplies is exactly what @Event is for.
   */
  @Event onConnect: (targetId: string) => void = () => {};
  /** Called when the user asks for a file transfer to `targetId`. */
  @Event onFileTransfer: (targetId: string) => void = () => {};

  /**
   * Called when a device has been removed, so the page can tell the other tab.
   *
   * The remote tab's recent list reads the same local store this page just cleared, and a
   * TabContent is kept alive after its first build, so it would otherwise keep showing the device
   * that was just deleted until the app restarted. An @Event now, for the same reason as
   * `onConnect`.
   */
  @Event onPeerRemoved: () => void = () => {};

  /**
   * The books, and which one is showing.
   *
   * Owned by the page rather than by this component, because the page's title bar shows the current
   * book's name and offers a chooser for it: two views of one piece of state, so it lives wherever
   * both can reach it. This component is still the one that reads the store and writes the list.
   *
   * These two were @Link, which is the one place this migration changes the shape of the data flow:
   * a V2 @Param is read-only, so the new list is handed to the page through `onBookNamesChange`
   * instead of being assigned here, and the page replaces its own state with it. Every `on…Change`
   * member below works the same way.
   */
  @Param bookNames: string[] = [];
  @Event onBookNamesChange: (value: string[]) => void = () => {};
  /** -1 means no book selected, so every book shows -- which is where the page's own state starts. */
  @Param bookFilter: number = -1;
  @Event onBookFilterChange: (value: number) => void = () => {};

  @Local private groups: PeerGroup[] = [];
  @Local private favourites: PeerRow[] = [];
  /**
   * Bumped whenever a favourite mark changes.
   *
   * The peer rows are keyed by id, so without it ForEach reuses the old node -- and the `menuItems`
   * array handed to PeerCard still says "收藏" after the user has just added it. The same trick the
   * recent list uses for online presence.
   */
  @Local private favouriteRevision: number = 0;
  /** The device whose action sheet is open; null when none. */
  private peerSheet: PeerRow | null = null;
  @Local private peerSheetOpen: boolean = false;
  /** Run after the sheet has actually gone (opening a dialog while it is still animating is racy). */
  private pendingPeerAction: (() => void) | null = null;
  @Local private recent: PeerRow[] = [];
  /**
   * Which list is showing.
   *
   * Owned by the page for the same reason the book selection is: the overflow menu in the title bar
   * offers the three lists, so it is a second view of this state.
   *
   * @Link in V1, @Param here. Nothing in this file ever switches list -- the page's menu does -- so
   * this is read-only with no change callback: the other three have one because something in here
   * writes them, and a callback that is never called would read as a write path that does not exist.
   */
  @Param subTab: number = TAB_ADDRESS_BOOK;
  /**
   * The search text.
   *
   * Owned by the page, because the field itself is in the title bar: it shares the bar's collapse
   * with the title, and only the page can put it there. @Link in V1, @Param in V2: the field reports
   * every keystroke through `onQueryChange`, and the page writes it back.
   */
  @Param query: string = '';
  @Event onQueryChange: (value: string) => void = () => {};
  /**
   * What the search field is showing right now.
   *
   * The field's own copy of the query, and what it is bound to. Binding it to the page's `@Param`
   * instead made every keystroke a round trip -- report up, page writes its state, new value comes
   * back down -- and the field re-rendered with a value that was one frame old. With a Chinese IME
   * that is visible: the composing text jumps or loses characters. The page still owns the query
   * (it filters the list), and an outside change to it is copied in by the monitor below.
   */
  @Local private searchText: string = '';
  @Local private signedIn: boolean = false;

  /** The tags in the books on screen, with the special untagged entry first. */
  @Local private tagNames: string[] = [];
  /** Which tags are selected, as indices into {@link tagNames}. Empty means no tag filter. */
  @Local private tagFilter: number[] = [];

  /**
   * Whether the list is showing only the devices the server reported as up.
   *
   * The summary line already counts them ("29 台设备 · 23 台在线"), which makes "show me those 23" the
   * obvious next question -- and until now the only answer was counting the dots. This is that
   * filter: one switch on the line that reports the number.
   */
  @Local private onlineOnly: boolean = false;
  /** Whether the filter panel is up. */
  @Local private sheetOpen: boolean = false;
  /**
   * The selections being made in the panel, applied only when the user confirms.
   *
   * Held apart from the live filters so closing the panel without confirming leaves the list as it
   * was. Editing the live values directly would make every tap take effect immediately and leave
   * nothing for a cancel to undo.
   */
  @Local private draftBook: number = -1;
  @Local private draftTags: number[] = [];
  /** Tag colours by name, from the account where it defines one and derived otherwise. */
  private tagColors: Record<string, string> = {};
  /**
   * Which devices the server reported as online.
   *
   * Keyed by id rather than stored on the rows, because the answer arrives separately from the
   * lists, and writing a flag into every row would rebuild the whole list on each poll.
   */


  private onlineTimerId: number = -1;
  /** Removes the foreground/background listener this page owns. */
  private stopLifecycleWatch: () => void = () => {};
  private editDialog: CustomDialogController | null = null;
  @Local private editTitle: ResourceStr = '';
  /**
   * What the field starts with, and then what it holds.
   *
   * One value for both: the dialog is the page's now (CustomContentDialog is itself a @CustomDialog,
   * so it belongs in the controller's builder -- see Index.serverSettingsDialogController), which
   * means the text being edited lives on the page rather than inside a component of its own.
   */
  @Local private editValue: string = '';
  @Local private editHint: ResourceStr = '';
  private editTargetId: string = '';
  private editIsNote: boolean = false;

  aboutToAppear(): void {
    this.searchText = this.query;
    this.reload();
    // The presence answer arrives through the shared bus rather than from a queue this page
    // drains itself: two screens draining one queue took each other's events.
    EventBus.getInstance().subscribe(EVENT_OWNER, (event: string) => this.onBusEvent(event));
    this.onlineTimerId = setInterval(() => {
      this.askWhoIsOnline();
    }, ONLINE_POLL_MS);
    this.stopLifecycleWatch = onAppLifecycleChange((active: boolean) => {
      this.setOnlinePollActive(active);
    });
  }

  aboutToDisappear(): void {
    this.stopLifecycleWatch();
    this.stopLifecycleWatch = () => {};
    if (this.onlineTimerId !== -1) {
      clearInterval(this.onlineTimerId);
      this.onlineTimerId = -1;
    }
    EventBus.getInstance().unsubscribe(EVENT_OWNER);
  }

  /**
   * Ask the server who is online only while the tab can be looked at.
   *
   * The presence poll asks the server every 15 seconds, which is wasted work while another app is
   * in front of this one -- and the event bus stops its own 100ms poll on the same switch.
   */
  private setOnlinePollActive(active: boolean): void {
    if (active) {
      if (this.onlineTimerId === -1) {
        this.onlineTimerId = setInterval(() => {
          this.askWhoIsOnline();
        }, ONLINE_POLL_MS);
      }
      this.askWhoIsOnline();
    } else if (this.onlineTimerId !== -1) {
      clearInterval(this.onlineTimerId);
      this.onlineTimerId = -1;
    }
  }

  /**
   * The page's revision counter moved, so the stores are read again.
   *
   * @Monitor instead of the @Watch this was: V2 decorates the method itself rather than naming it
   * in the decorator on the variable. The name and the body are the ones the @Watch used.
   */
  @Monitor('peersRevision')
  onRevisionChanged(monitor: IMonitor): void {
    this.reload();
  }

  /**
   * The page changed the query from outside the field.
   *
   * The field is the editor (see searchText); this is the one other way the query moves -- the
   * title bar clearing the search, or a filter change that resets it -- and the field has to follow.
   */
  @Monitor('query')
  onQueryChanged(monitor: IMonitor): void {
    if (this.query !== this.searchText) {
      this.searchText = this.query;
    }
  }

  /**
   * Read all three lists, then ask who is online.
   *
   * Each source is read in its own guarded step: they are separate calls into the core and any of
   * them can fail on its own, so one failing must not cost the other two -- and the log has to say
   * which one.
   */
  private reload(): void {
    // Read once and hand to every list: the recent and favourite lists resolve their rows against
    // the same book, so a second read would let the two disagree if it were written between them.
    let book: AddressBook = {};
    try {
      book = loadAddressBook();
      this.signedIn = (book.access_token ?? '').length > 0;
      const shape = shapeOf(book);
      this.groups = shape.groups;
      // Handed back to the page rather than assigned here: a V2 @Param is read-only, so the books
      // travel the other way (see the member comment at the top). The checks below read
      // `shape.bookNames` for the same reason -- `this.bookNames` still holds the old list until the
      // page has written the new one and it has been synced down again.
      this.onBookNamesChange(shape.bookNames);
      this.tagNames = shape.tagNames;
      this.tagColors = shape.tagColors;
      // A filter that outlives the list it referred to would hide everything with nothing on
      // screen to explain why, so it is dropped when the books it indexed are gone.
      if (this.bookFilter >= shape.bookNames.length) {
        this.onBookFilterChange(shape.bookNames.length > 1 ? 0 : -1);
      }
      if (this.tagFilter.some((i: number) => i > this.tagNames.length + 1)) {
        this.tagFilter = [];
      }
    } catch (e) {
      AppLog.e(TAG, 'address book unreadable: %{public}s', messageOf(e));
    }
    try {
      this.favourites = favouritesOf(book);
    } catch (e) {
      AppLog.e(TAG, 'favourites unreadable: %{public}s', messageOf(e));
    }
    try {
      this.recent = recentOf(book);
    } catch (e) {
      AppLog.e(TAG, 'recent peers unreadable: %{public}s', messageOf(e));
    }
    this.askWhoIsOnline();
  }

  /**
   * Ask the server which of the listed devices are online.
   *
   * Nothing comes back from the call, so the answer is picked up in {@link drainEvents}. Asking
   * about only the ids on screen keeps the query small, and asking about none would be a wasted
   * round trip.
   */
  private askWhoIsOnline(): void {
    try {
      const ids = this.allIds();
      if (ids.length > 0) {
        queryOnlines(ids);
      }
    } catch (e) {
      // Presence is best effort: the list is usable without it, and an error here would be noise
      // on a device that is simply offline.
      AppLog.d(TAG, 'online query skipped: %{public}s', messageOf(e));
    }
  }

  /** Every id currently listed, across all three sources, without duplicates. */
  private allIds(): string[] {
    const seen: Record<string, boolean> = {};
    const out: string[] = [];
    const add = (rows: PeerRow[]): void => {
      for (const row of rows) {
        if (row.id.length > 0 && !seen[row.id]) {
          seen[row.id] = true;
          out.push(row.id);
        }
      }
    };
    for (const group of this.groups) {
      add(group.peers);
    }
    add(this.favourites);
    add(this.recent);
    return out;
  }

  /**
   * Take the presence answer, and only that.
   *
   * Returns false rather than true, because another list on the same screen asks about its own
   * devices and the answer is a single event covering whichever query the server happened to reply
   * to. Both lists have to see every answer and keep the part that is theirs; taking it here would
   * leave the recent list showing nothing, or the address book clearing itself when the answer was
   * about a device it does not list.
   */
  private onBusEvent(event: string): boolean {
    if (event.indexOf('callback_query_onlines') < 0) {
      return false;
    }
    try {
      const parsed = JSON.parse(event) as OnlineEvent;
      // Into the shared store, the same one the recent list reads. Kept per page before this, which
      // is what made one list show a device as online while the other showed it offline: each wrote
      // whichever answer its own subscriber happened to receive. Merging is inside the store now --
      // an answer names only the ids that were asked about, so it must never clear the rest.
      presence().apply(splitIds(parsed.onlines), splitIds(parsed.offlines));
    } catch (e) {
      AppLog.w(TAG, 'could not read presence: %{public}s', messageOf(e));
    }
    return false;
  }

  private visibleGroups(): PeerGroup[] {
    const wanted = this.searchText.trim().toLowerCase();
    let source: PeerGroup[];
    if (this.subTab === TAB_FAVOURITES) {
      source = [{ name: '', peers: this.favourites } as PeerGroup];
    } else if (this.subTab === TAB_RECENT) {
      source = [{ name: '', peers: this.recent } as PeerGroup];
    } else {
      source = this.groups;
    }
    const selectedTags = this.selectedTagNames();

    const out: PeerGroup[] = [];
    for (const group of source) {
      const matched: PeerRow[] = [];
      for (const peer of group.peers) {
        if (this.bookFilter >= 0 && this.subTab === TAB_ADDRESS_BOOK && peer.book !== this.bookFilter) {
          continue;
        }
        if (!hitsTags(selectedTags, peer.tags)) {
          continue;
        }
        // The device name and the account's own name for it are both worth matching, because a
        // user may have either in mind.
        if (wanted.length > 0 &&
            !peer.title.toLowerCase().includes(wanted) &&
            !peer.hostname.toLowerCase().includes(wanted) &&
            !peer.id.includes(wanted)) {
          continue;
        }
        if (this.onlineOnly && this.subTab === TAB_ADDRESS_BOOK && presence().isOnline(peer.id) !== true) {
          continue;
        }
        matched.push(peer);
      }
      if (matched.length > 0) {
        out.push({ name: group.name, peers: matched });
      }
    }
    return out;
  }

  /**
   * The selected tag names.
   *
   * Chip index 0 is "all" and selects nothing, 1 is the untagged entry, and real tags start at 2 --
   * the leading entries are what make those choices expressible, since the chip group only reports
   * positions.
   */
  private selectedTagNames(): string[] {
    const out: string[] = [];
    for (const index of this.tagFilter) {
      if (index === 0) {
        continue;
      }
      if (index === 1) {
        out.push(UNTAGGED);
      } else if (index - 2 < this.tagNames.length) {
        out.push(this.tagNames[index - 2]);
      }
    }
    return out;
  }

  /** The tags to filter by, which are the ones the shown books define. */
  private filterableTags(): string[] {
    return this.tagNames;
  }

  private hasAnyPeer(): boolean {
    return this.groups.length > 0 || this.favourites.length > 0 || this.recent.length > 0;
  }

  // --- dialogs ----------------------------------------------------------------

  private openRename(peer: PeerRow): void {
    this.editIsNote = false;
    this.editTargetId = peer.id;
    this.editTitle = $r('app.string.address_book_rename');
    this.editValue = peer.title;
    this.editHint = $r('app.string.address_book_rename_hint');
    this.showEditDialog();
  }

  private openNote(peer: PeerRow): void {
    this.editIsNote = true;
    this.editTargetId = peer.id;
    this.editTitle = $r('app.string.address_book_note');
    this.editValue = '';
    this.editHint = $r('app.string.address_book_note_hint');
    try {
      this.editValue = readNote(peer.id);
    } catch (e) {
      AppLog.w(TAG, 'could not read the note: %{public}s', messageOf(e));
    }
    this.showEditDialog();
  }

  /**
   * Open the edit dialog.
   *
   * The controller is rebuilt for each open so it captures the peer being edited; one long-lived
   * controller would keep whichever peer it was first given. CustomContentDialog is the builder
   * itself, which is how the component is documented -- wrapping it in a @CustomDialog of our own
   * left the dialog with no surface and made its buttons untappable.
   */
  private showEditDialog(): void {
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
      promptAction.showToast({ message: $r('app.string.address_book_saved') });
      this.reload();
    } catch (e) {
      AppLog.e(TAG, 'could not save: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.address_book_save_failed') });
    }
  }

  // --- view -------------------------------------------------------------------

  /**
   * The tab body.
   *
   * Two rows of chrome: the tags, then the search. The address book and tag filters once sat here as
   * their own rows -- a dropdown plus a scrolling chip strip -- then moved into a panel behind a
   * button, and have now settled: the book is chosen from the title bar, and the tags are the row
   * above, showing their own state. The strip of removable "active filter" chips that used to sit
   * here is gone with them, since the tag row now shows what is on.
   */
  build() {
    // One list, with the search field and the tag row as its first item.
    //
    // They used to sit in a column above the list, where nothing could move them: scrolling left
    // them pinned while the devices slid underneath, which reads as two unrelated panes rather than
    // one page. Inside the list they retreat with everything else and pass under the title bar,
    // which is what the bar's transparency and its blur are there to show -- and it needs no
    // scroll bookkeeping, because the platform is already doing the scrolling.
    List({ scroller: this.bookScroller }) {
      // See common/NavigationMetrics: this is the large title's space, inside the scroll so it
      // leaves with the title instead of becoming a blank band above the list.
      ListItem() {
        Row().height(TITLE_BAR_HEIGHT_FULL).width('100%')
      }
      ListItem() {
        Column({ space: $r('app.float.space_md') }) {
          this.buildSearchField()
          this.buildHeaderRow()
        }
        .width('100%')
        // The gap the column above used to provide between the tag row and the first card.
        .padding({ bottom: $r('app.float.space_md') })
      }

      if (!this.hasAnyPeer() && !this.signedIn) {
        ListItem() {
          this.buildEmptyState($r('sys.symbol.key'), $r('app.string.ab_signed_out'),
            $r('app.string.ab_signed_out_hint'))
        }
      } else if (this.visibleGroups().length === 0) {
        ListItem() {
          this.buildEmptyState(
            this.searchText.length > 0 || this.activeFilters().length > 0
              ? $r('sys.symbol.magnifyingglass')
              : $r('sys.symbol.book'),
            this.searchText.length > 0 || this.activeFilters().length > 0
              ? $r('app.string.ab_no_match')
              : $r('app.string.ab_empty'),
            this.searchText.length > 0 || this.activeFilters().length > 0
              ? $r('app.string.ab_no_match_hint')
              : $r('app.string.ab_empty_hint'),
            this.searchText.length > 0 || this.activeFilters().length > 0
              ? undefined
              : $r('app.media.ill_empty_connect')
          )
        }
      } else {
        // ListItemGroup gives the book headings. The spacing that separates the cards is set on
        // the GROUP, not on the List: List({ space }) only separates items sitting directly in the
        // list, so with every device inside a group it had no effect at all and the cards rendered
        // flush against each other as one continuous white block.
        ForEach(this.visibleGroups(), (group: PeerGroup) => {
          // Attributes AFTER the child block, which is the canonical ArkUI shape. They used to sit
          // between the constructor and the `{`, and DevEco's inline ArkTS checker reads that as
          // "Only UI component syntax can be written here" -- red under every brace of the group,
          // while hvigor compiled it. One order is accepted by both tools; this is it.
          ListItemGroup({ header: this.buildGroupHeader(group.name), space: ROW_GAP }) {
            ForEach(group.peers, (peer: PeerRow) => {
              // The platform's own swipe area, but with written labels. HDS's icon-only swipe
              // actions were impossible to tell apart at a glance (doc vs doc_text read as two
              // blank squares); a text + symbol button says what it does without guessing.
              ListItem() {
                this.buildRow(peer)
              }
              .swipeAction({ end: this.buildSwipeActions(peer) })
            }, (peer: PeerRow) => peer.id + ':' + this.favouriteRevision)
          }
          .backgroundColor(Color.Transparent)
          .borderRadius($r('app.float.radius_control'))
          .clip(false)
        }, (group: PeerGroup) => group.name + ':' + group.peers.length
          + ':' + this.favouriteRevision)
      }
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    // Draw rows under the transparent title bar; the first item is the title's own blank.
    .clip(false)
    // The cards carry their own background, so the list must not paint over the gaps between
    // them -- a list background here is what turned the spacing invisible.
    .backgroundColor(Color.Transparent)
    // Room for the floating bar, added INSIDE the list rather than by shrinking it. The list still
    // reaches the bottom of the screen, so cards scroll underneath the bar and its translucent
    // material has content to blur -- which is the whole point of a floating bar. Insetting the
    // container instead left the bar sitting over empty background, where it read as a solid band.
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
   * The search field.
   *
   * Filled with the card colour and given a hairline, because the field's usual fill is invisible
   * here. The theme's input_bg (#F2F3F5) and its page background (#F1F3F5) are the same colour to
   * within a rounding error -- measured off a device screenshot as 242,243,245 for both -- so the
   * field drew as a slightly-darker rectangle of nothing, and there was no way to tell where it
   * began or that it could be typed into.
   *
   * The card colour is the right fill for it: it is what the device cards below use, so the field
   * reads as one more surface on the page rather than as a hole in it. Both themes keep the
   * distinction -- white on grey here, #1A1A1A on black in the dark one.
   */
  @Builder
  private buildSearchField() {
    Search({ value: this.searchText, placeholder: $r('app.string.ab_search_hint') })
      .key(ADDRESS_BOOK_SEARCH_KEY)
      .width('100%')
      // control_height rather than field_height: this field is 40 today and raising it to 48 would
      // move the whole list down. DESIGN.md §3 asks for field_height on every input, so one of the
      // two has to give -- see the reported deviation rather than changing the layout here.
      .height($r('app.float.control_height'))
      .backgroundColor($r('app.color.bg_card'))
      .placeholderColor($r('app.color.input_placeholder'))
      .borderRadius($r('app.float.radius_control'))
      .border({ width: 1, color: $r('app.color.border_subtle') })
      .onChange((value: string) => {
        // The field keeps its own text and reports it: see searchText for why the value is not
        // bound straight to the page's query.
        this.searchText = value;
        this.onQueryChange(value);
      })
  }

  /**
   * The tags of the books on screen, as a row of choices.
   *
   * These used to live behind a "筛选" button, in a panel that also chose the address book. Both
   * halves of that panel have since moved out: the book is chosen from the title bar, and the tags
   * are here. What was left of the button was a control that opened a panel containing one thing.
   *
   * Each choice is composed from a dot, the tag's name and a hit area rather than being a ChipGroup
   * entry. ChipGroup cannot carry a per-item colour -- its label options declare only `text` and
   * its icon options only `src` and `size` -- and the colour is the point: it is the key to the
   * dots on the cards in the list below. This is the one place the platform's component cannot
   * express what the design needs.
   *
   * The row scrolls sideways rather than wrapping, so it keeps to one line however many tags a book
   * has, and the list below keeps its room.
   */
  @Builder
  private buildHeaderRow() {
    Column({ space: $r('app.float.space_sm') }) {
      // How much is here and how much of it is reachable, in one line. A list this long is
      // scanned for a particular machine, and "which of these are even on" is the first question
      // a user has; answering it from the presence dots alone means counting them.
      if (this.hasAnyPeer()) {
        Row({ space: $r('app.float.space_sm') }) {
          Text(this.summaryText())
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
            // The dots say the same thing one device at a time, so a screen reader gets the count
            // instead of a long run of "online/offline" per row.
            .accessibilityText(this.summaryText())

          // Only the book has presence to filter by: the other two sub-tabs come from this device.
          if (this.subTab === TAB_ADDRESS_BOOK) {
            Text($r('app.string.ab_online_only'))
              .fontSize($r('app.float.font_caption'))
              .fontColor(this.onlineOnly
                ? $r('app.color.on_brand') : $r('app.color.text_secondary'))
              .padding({
                left: $r('app.float.space_sm'), right: $r('app.float.space_sm'),
                top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs')
              })
              .borderRadius($r('app.float.radius_control'))
              .backgroundColor(this.onlineOnly
                ? $r('app.color.brand') : $r('app.color.bg_subtle'))
              .accessibilityText($r('app.string.ab_online_only'))
              .onClick(() => {
                this.onlineOnly = !this.onlineOnly;
              })
          }
        }
        .width('100%')
        .alignItems(VerticalAlign.Center)
      }
      // Only the address book has books and tags to filter by; favourites and recent devices come
      // from this device and carry neither. A book with no tags of its own has nothing to offer
      // here either, since the row would be just "all" and "untagged".
      if (this.subTab === TAB_ADDRESS_BOOK && this.filterableTags().length > 0) {
        Scroll() {
          Row({ space: $r('app.float.space_sm') }) {
            ForEach(this.tagChoiceLabels(), (label: string) => {
              // The platform's Chip, not a hand-built dot-and-text pill.
              //
              // This used to be composed by hand, with a note saying the platform's component
              // could not carry a per-tag colour. That is true of ChipGroup's icon options, which
              // carry only `src` and `size` -- but a Chip used on its own takes a prefixIcon with
              // its own fillColor and activatedFillColor, which is exactly what was needed. The
              // hand-built version also had to restate the selected state for a screen reader; the
              // Chip reports it itself through activated.
              Chip({
                prefixSymbol: {
                  normal: new SymbolGlyphModifier($r('sys.symbol.circle_fill'))
                    .fontColor([this.tagChoiceColor(label)]),
                  // White on the filled chip. The dot's job is to key this label to the coloured
                  // dots on the cards below; a selected chip is already identified by its fill, and
                  // a grey or green dot on brand blue mostly disappears.
                  activated: new SymbolGlyphModifier($r('sys.symbol.circle_fill'))
                    .fontColor([$r('app.color.on_brand')])
                },
                label: {
                  text: this.textOf(this.tagChoiceText(label)),
                  fontColor: $r('app.color.text_body'),
                  activatedFontColor: $r('app.color.on_brand')
                },
                size: ChipSize.SMALL,
                activated: this.isTagChosen(label),
                backgroundColor: $r('app.color.bg_card'),
                // Filled in the brand colour when selected, not a slightly-greyer white.
                //
                // The subtle background with brand-coloured text read as barely selected on a
                // white card -- the fill was one shade off the card behind it, so the only signal
                // was the text colour. A solid fill with white text is the state the platform's
                // own selection controls use, and it is the one a user can see at a glance.
                activatedBackgroundColor: $r('app.color.brand'),
                // Off by default. The chip's default is ON, which put an X on every tag -- a
                // second way to clear the filter, sitting on the same target as the way to turn
                // one on. The hand-built pill had no close control and this should not add one.
                allowClose: false,
                // The chip has no accessibilityText of its own; the description is where the
                // on/off state goes, because the label already carries the tag's name and colour
                // is not something a reader can see.
                accessibilityDescription: this.tagChoiceA11y(label),
                accessibilitySelectedType: AccessibilitySelectedType.CHECKED,
                onClicked: () => {
                  this.toggleTag(this.tagChoiceIndex(label));
                }
              })
            }, (label: string) => label)
          }
          .padding({ left: 0, right: 0 })
            .padding({ right: $r('app.float.space_md') })
        }
        .width('100%')
        .scrollBar(BarState.Off)
        .fadingEdge(true)
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .align(Alignment.Start)
      }
    }
    .width('100%')
  }

  /**
   * "5 台设备 · 3 台在线", for the list currently on screen.
   *
   * Counted from what is actually visible rather than from the stores: a tag or book filter
   * changes which devices are in front of the user, and a total that ignored the filter would
   * describe a list they are not looking at.
   *
   * The online count is omitted where presence is not known -- favourites and recent devices are
   * read from this device and nothing here says whether the peer is up.
   */
  private summaryText(): string {
    const groups = this.visibleGroups();
    let total = 0;
    let online = 0;
    for (const group of groups) {
      for (const peer of group.peers) {
        total++;
        if (presence().isOnline(peer.id)) {
          online++;
        }
      }
    }
    // The devices count always; the online one only in the book, which is the only list with a
    // presence to report. Both strings are of the form "%d 台设备", so the count is substituted
    // rather than appended -- word order differs between languages.
    const devices = this.countText($r('app.string.ab_summary_devices'), total);
    if (this.subTab !== TAB_ADDRESS_BOOK) {
      return devices;
    }
    return devices + ' · ' + this.countText($r('app.string.ab_summary_online'), online);
  }

  /**
   * A "%d …" resource with the count filled in.
   *
   * ArkTS's `$r` takes format arguments only through `resourceManager`, which needs a context
   * this component does not hold; the one placeholder is therefore replaced here. The string is
   * read once per call, and the placeholder is the only thing replaced.
   */
  private countText(template: Resource, count: number): string {
    try {
      const text = getContext(this).resourceManager.getStringSync(template.id);
      return text.replace('%d', count.toString());
    } catch (e) {
      // A count is not worth losing the row over; the number alone still says something.
      return count.toString();
    }
  }

  /**
   * A tag chip, as a screen reader should hear it.
   *
   * The visual state is colour -- brand blue on a tinted pill -- which conveys nothing to a reader.
   * So the label carries "selected" explicitly, and the two synthetic entries ("all", "untagged")
   * read out their translated names rather than their keys.
   */
  private tagChoiceA11y(label: string): string {
    const name = this.tagChoiceText(label);
    const text = typeof name === 'string' ? name : label;
    return this.isTagChosen(label)
      ? `${text}, ${this.selectedWord()}`
      : text;
  }

  /** The word for "on", for the chip labels. */
  private selectedWord(): string {
    try {
      return getContext(this).resourceManager.getStringSync($r('app.string.a11y_selected').id);
    } catch (e) {
      return 'selected';
    }
  }

  /**
   * The tag choices, in the order they are shown: all, untagged, then each tag.
   *
   * The names are the labels; the position in this list is what the selection stores, so the two
   * have to be derived from one another rather than kept as parallel tables that can drift.
   */
  private tagChoiceLabels(): string[] {
    const out: string[] = [ALL_TAGS, UNTAGGED_LABEL];
    for (const tag of this.filterableTags()) {
      out.push(tag);
    }
    return out;
  }

  /** The selection index a label stands for. */
  private tagChoiceIndex(label: string): number {
    return this.tagChoiceLabels().indexOf(label);
  }

  /**
   * What a choice says on screen.
   *
   * The two leading entries are keys rather than names -- they have to survive translation, since
   * they are matched against in three places -- so the text is looked up by key here, and a real
   * tag's own name is used as it is.
   */
  private tagChoiceText(label: string): ResourceStr {
    if (label === ALL_TAGS) {
      return $r('app.string.ab_all');
    }
    if (label === UNTAGGED_LABEL) {
      return $r('app.string.ab_untagged');
    }
    return label;
  }

  /**
   * The colour shown beside a choice: each tag's own, and the palette's neutral for the two entries
   * that are not tags.
   */
  private tagChoiceColor(label: string): ResourceColor {
    if (label === ALL_TAGS || label === UNTAGGED_LABEL) {
      return $r('app.color.text_hint');
    }
    return this.tagColors[label] ?? derivedTagColor(label);
  }

  /** Whether a tag choice is currently on. "All" reads as on when nothing else is. */
  private isTagChosen(label: string): boolean {
    const index = this.tagChoiceIndex(label);
    return this.tagFilter.length === 0 ? index === 0 : this.tagFilter.indexOf(index) >= 0;
  }

  /**
   * Turn one tag choice on or off, applying it at once.
   *
   * There is no draft any more: the panel that needed one to decide before applying is gone, and a
   * tap on a chip is its own confirmation. Choosing "all" clears the rest, because it stands for
   * the absence of a filter and holding it alongside a tag would mean two contradictory things.
   */
  private toggleTag(index: number): void {
    if (index === 0) {
      this.tagFilter = [];
      return;
    }
    const next: number[] = [];
    let found = false;
    for (const existing of this.tagFilter) {
      if (existing === index) {
        found = true;
      } else {
        next.push(existing);
      }
    }
    if (!found) {
      next.push(index);
    }
    this.tagFilter = next;
  }

  /**
   * What is currently filtering the list, each removable on its own.
   *
   * Shown only while something is applied, so it costs nothing in the ordinary case, and each chip
   * can be dropped without reopening the panel.
   */
  @Builder
  private buildActiveFilters() {
    Scroll() {
      Row({ space: $r('app.float.space_sm') }) {
        ForEach(this.activeFilters(), (filter: AppliedFilter) => {
          Row({ space: $r('app.float.space_xs') }) {
            Text(filter.label)
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.brand_text'))
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize($r('app.float.font_caption'))
              .fontColor([$r('app.color.brand_text')])
          }
          .padding({ left: $r('app.float.space_md'), right: $r('app.float.space_md'), top: $r('app.float.space_xs'), bottom: $r('app.float.space_xs') })
          .backgroundColor($r('app.color.bg_subtle'))
          .borderRadius($r('app.float.radius_control'))
          .onClick(() => {
            this.clearFilter(filter);
          })
        }, (filter: AppliedFilter) => filter.kind + filter.index.toString())

        Text($r('app.string.address_book_clear_all'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .padding({
            left: $r('app.float.space_xs'), top: 5, bottom: 5
          })
          .onClick(() => {
            this.onBookFilterChange(this.bookNames.length > 1 ? 0 : -1);
            this.tagFilter = [];
          })
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .align(Alignment.Start)
    // Same reason as the tag row: a horizontal row of chips ends at the screen edge, and a fade is
    // what says the row continues.
    .fadingEdge(true)
  }

  /**
   * Whatever is currently applied, as the removable chips.
   *
   * Each carries what it is alongside what it reads as. They used to be identified for removal by
   * their own label, which worked only while every label was a plain string that could be compared
   * -- and stops working the moment one of them is translated, because the chip then shows a
   * resource and the comparison is against a key. Identity and presentation are separate things and
   * are kept separate here.
   */
  private activeFilters(): AppliedFilter[] {
    const out: AppliedFilter[] = [];
    if (this.subTab === TAB_ADDRESS_BOOK && this.bookFilter >= 0 && this.bookFilter < this.bookNames.length) {
      out.push({ kind: FILTER_BOOK, index: this.bookFilter, label: this.bookNames[this.bookFilter] });
    }
    for (const index of this.tagFilter) {
      // Chip 0 is "all", which is the absence of a filter and so is never shown as one.
      if (index === 0) {
        continue;
      }
      if (index === 1) {
        out.push({ kind: FILTER_TAG, index: index, label: $r('app.string.address_book_uncategorized') });
      } else if (index - 2 < this.tagNames.length) {
        out.push({ kind: FILTER_TAG, index: index, label: this.tagNames[index - 2] });
      }
    }
    return out;
  }

  /** How many filters are applied, for the badge. Books and tags both count. */
  private activeFilterCount(): number {
    return this.activeFilters().length;
  }

  /** Remove one applied filter. */
  private clearFilter(filter: AppliedFilter): void {
    if (filter.kind === FILTER_BOOK) {
      this.onBookFilterChange(this.bookNames.length > 1 ? 0 : -1);
      return;
    }
    this.tagFilter = this.tagFilter.filter((index: number) => index !== filter.index);
  }


  /**
   * The two actions revealed by sliding a row: rename and remove.
   *
   * The previous HDS swipe actions were symbols only (doc / doc_text); in use they were two
   * monochrome squares with no way to tell which was which. Written labels make both actions
   * readable before tapping, and the destructive one is red.
   */
  @Builder
  private buildSwipeActions(peer: PeerRow) {
    Row({ space: $r('app.float.space_sm') }) {
      this.buildSwipeButton($r('app.string.address_book_rename'), $r('sys.symbol.square_and_pencil'),
        $r('app.color.brand'), () => {
          this.openRename(peer);
        })
      this.buildSwipeButton($r('app.string.peer_remove'), $r('sys.symbol.xmark'),
        $r('app.color.danger'), () => {
          this.confirmRemove(peer);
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

  @Builder
  private buildGroupHeader(name: string) {
    // A single-book list does not need a heading saying which book it is; the sub-tab already says
    // that, and a heading above a lone group is noise.
    if (name.length === 0 || this.visibleGroups().length < 2) {
      // A gap the size of the half step, kept as a token rather than as a bare height.
      Row().height($r('app.float.space_xs'))
    } else {
      // Through the shared mapping, not printed raw: the account's own book arrives from the server
      // as the English key "My address book", and this heading used to show exactly that.
      Text(bookDisplayName(name))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .padding({
          left: $r('app.float.space_xs'), top: 10, bottom: $r('app.float.space_xs')
        })
    }
  }

  /**
   * One device.
   *
   * The icon identifies the platform at a glance, which is how the original client lets a user
   * pick between several machines without reading every name. The dot is the presence the server
   * reported and sits at the end of the row: it changes on its own, and putting it beside the name
   * would shift the text every time a device came online.
   */
  @Builder
  private buildRow(peer: PeerRow) {
    PeerCard({
      title: peer.title,
      // The grouped form, which is how an id is written everywhere a person reads it. The row
      // key is the bare id; showing that here put an unbroken run of digits under every name and
      // made Recent and the book disagree about the same machine.
      // Split: the hostname is what truncates, the id is what must stay readable.
      subtitle: peer.hostname.length > 0 && peer.hostname !== peer.title ? peer.hostname : '',
      idText: formatId(peer.id),
      platform: peer.platform,
      online: presence().isOnline(peer.id),
      hasPassword: peer.hasPassword,
      tags: peer.tags,
      // A plain member handed to a V2 child, and only read there: the map is replaced wholesale, so
      // a whole-value change is all the child needs. No V1 → V2 compatibility mark -- both ends are
      // V2 now, and the mark is defined to be a pass-through for a V2 object.
      tagColors: this.tagColors,
      menuItems: this.peerMenu(peer),
      // The row is one thing to tap and one thing to hear: name, id, presence. The pieces are
      // separate Texts otherwise, and a reader would stop between each of them.
      a11yText: this.peerA11y(peer),
      onConnect: () => {
        this.openPeerSheet(peer);
      }
    })
  }

  /**
   * Show the device's action sheet instead of connecting on the first tap.
   *
   * A row tap used to dial the peer immediately. A finger that landed a row too high, or a glance
   * at the id, could start a session; this is the second level the list needs. Connect, file
   * transfer and the management actions all live on the sheet with the device's name in front.
   */
  private openPeerSheet(peer: PeerRow): void {
    this.peerSheet = peer;
    this.peerSheetOpen = true;
  }

  /** Close the sheet, then run the action once it is gone (dialogs and sheets cannot overlap). */
  private dismissPeerSheetThen(action: () => void): void {
    this.pendingPeerAction = action;
    this.peerSheetOpen = false;
  }

  @Builder
  private buildPeerActionSheet() {
    if (this.peerSheet !== null) {
      PeerActionSheet({
        title: this.peerSheet.title,
        subtitle: this.peerSheet.hostname.length > 0 && this.peerSheet.hostname !== this.peerSheet.title
          ? this.peerSheet.hostname : '',
        idText: formatId(this.peerSheet.id),
        platform: this.peerSheet.platform,
        online: presence().isOnline(this.peerSheet.id),
        showPresence: true,
        hasPassword: this.peerSheet.hasPassword,
        onConnect: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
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
              this.openRename(this.peerSheet);
            }
          });
        },
        onNote: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
              this.openNote(this.peerSheet);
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
              this.forgetPassword(this.peerSheet);
            }
          });
        },
        onRemove: () => {
          this.dismissPeerSheetThen(() => {
            if (this.peerSheet !== null) {
              this.confirmRemove(this.peerSheet);
            }
          });
        }
      })
    }
  }

  /**
   * A device row as one sentence.
   *
   * Presence is spelt out because it is drawn as a coloured dot, which says nothing at all when
   * read out; the same applies to the key glyph beside a name.
   */
  private peerA11y(peer: PeerRow): string {
    const parts: string[] = [peer.title, formatId(peer.id)];
    const state = presence().isOnline(peer.id)
      ? $r('app.string.peer_online')
      : $r('app.string.peer_offline');
    parts.push(this.textOf(state));
    if (peer.hasPassword) {
      parts.push(this.textOf($r('app.string.peer_has_password')));
    }
    if (peer.tags.length > 0) {
      // The coloured dots are hidden from a reader, so the names have to be part of the row's
      // single sentence -- otherwise a tag (a reason to reach for this device) is never spoken.
      parts.push(this.textOf($r('app.string.address_book_tags')) + ' ' + peer.tags.join(', '));
    }
    return parts.join(', ');
  }

  /** A resource or string as text. */
  private textOf(value: ResourceStr): string {
    if (typeof value === 'string') {
      return value;
    }
    try {
      return getContext(this).resourceManager.getStringSync(value.id);
    } catch (e) {
      return '';
    }
  }

  /** The per-device actions, as a menu rather than a row of buttons. */
  private peerMenu(peer: PeerRow): MenuElement[] {
    return [
      {
        value: $r('app.string.address_book_rename'),
        action: () => {
          this.openRename(peer);
        }
      },
      {
        value: $r('app.string.address_book_note'),
        action: () => {
          this.openNote(peer);
        }
      },
      {
        value: $r('app.string.address_book_connect'),
        action: () => {
          this.onConnect(peer.id);
        }
      },
      {
        value: $r('app.string.home_file_transfer'),
        action: () => {
          this.onFileTransfer(peer.id);
        }
      },
      {
        value: $r('app.string.peer_copy_id'),
        action: () => {
          this.copyPeerId(peer.id);
        }
      },
      {
        // The favourites list is built from this same store, so toggling here is the only way
        // to put a device into it (previously the list could only lose entries on removal).
        value: this.isFavourite(peer.id)
          ? $r('app.string.peer_unfavourite')
          : $r('app.string.peer_favourite'),
        action: () => {
          this.toggleFavourite(peer);
        }
      },
      {
        // Missing until now: the recent list offered it, this one did not, so a device that was
        // only in the account's book could not have its saved password cleared from either place.
        value: $r('app.string.peer_forget_password'),
        action: () => {
          this.forgetPassword(peer);
        }
      },
      {
        value: $r('app.string.peer_remove'),
        action: () => {
          this.confirmRemove(peer);
        }
      }
    ];
  }

  /** Whether a device is in the local favourites list. */
  private isFavourite(rawId: string): boolean {
    const id = idKey(rawId);
    try {
      return loadFavouritePeerIds().some((fav: string) => idKey(fav) === id);
    } catch (e) {
      AppLog.w(TAG, 'could not read the favourite list: %{public}s', messageOf(e));
      return false;
    }
  }

  /** Add or remove one device from favourites, then re-read the three lists. */
  private toggleFavourite(peer: PeerRow): void {
    const id = idKey(peer.id);
    try {
      const current = loadFavouritePeerIds().map((fav: string) => idKey(fav));
      const exists = current.indexOf(id) >= 0;
      const next = exists
        ? current.filter((fav: string) => fav !== id)
        : current.concat([id]);
      storeFavouritePeerIds(next);
      this.favouriteRevision += 1;
      promptAction.showToast({
        message: exists ? $r('app.string.peer_unfavourited') : $r('app.string.peer_favourited')
      });
      this.reload();
    } catch (e) {
      AppLog.w(TAG, 'could not update the favourite mark: %{public}s', messageOf(e));
    }
  }

  /** Put this device's id on the pasteboard so it can be handed to another machine. */
  private copyPeerId(rawId: string): void {
    const id = idKey(rawId);
    ClipboardBridge.getInstance().setText(id).then((ok: boolean) => {
      promptAction.showToast({
        message: ok ? $r('app.string.peer_copy_id_done') : $r('app.string.peer_copy_id_failed')
      });
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not copy the peer id: %{public}s', messageOf(e));
      promptAction.showToast({ message: $r('app.string.peer_copy_id_failed') });
    });
  }

  /**
   * Ask before removing, then remove from wherever the row came from.
   *
   * Removing used to have no entry at all: `peer_remove` and `peer_remove_confirm` were both in
   * the strings file while the menu offered only rename, note and connect. That left the one
   * irreversible action on this page with no door -- and no confirmation behind it -- while
   * disconnecting a session, which costs nothing, did ask.
   *
   * What removal means depends on the list, as in the desktop client: a device in the account's
   * book is deleted from the server, a favourite only loses its mark, and a "recent" entry is
   * forgotten on this device. A device that is all three is removed from the book and its local
   * record cleared, which is what the message says.
   */
  private confirmRemove(peer: PeerRow): void {
    AlertDialog.show({
      // The name the row shows, so it is obvious which of several simiilarly named machines is
      // about to go.
      title: $r('app.string.peer_remove_confirm', peer.title),
      message: $r('app.string.ab_remove_confirm_hint'),
      primaryButton: {
        value: $r('app.string.common_cancel'),
        action: () => {}
      },
      secondaryButton: {
        value: $r('app.string.peer_remove'),
        fontColor: $r('app.color.danger'),
        action: () => {
          this.removePeer(peer);
        }
      },
      cancel: () => {}
    });
  }

  /**
   * Carry out a removal, for every source the row belongs to.
   *
   * Asynchronous because the book lives on the server, and guarded because a failed removal must
   * leave the row on screen -- reloading from the stores only after the server has answered is
   * what makes the list show what actually happened rather than what was asked for.
   */
  private async removePeer(peer: PeerRow): Promise<void> {
    const id = idKey(peer.id);
    // The local record first: it is synchronous, it is this device's own, and it is what the
    // recent list reads. Doing it first also means a server that refuses cannot leave a stale
    // local entry behind.
    try {
      removePeer(id);
    } catch (e) {
      AppLog.w(TAG, 'could not clear the local peer record: %{public}s', messageOf(e));
    }
    // And the password, which lives in a second place: the app's own preferences key, the one a
    // session sends. Removing only the core's record left that behind, so reconnecting to the same
    // id skipped the password prompt for a device the user had just deleted.
    ConfigManager.getInstance().removePeerPassword(id).catch((e: Object) => {
      AppLog.w(TAG, 'could not clear the saved password: %{public}s', messageOf(e));
    });
    try {
      const favourites = loadFavouritePeerIds().map((fav: string) => idKey(fav));
      if (favourites.indexOf(id) >= 0) {
        storeFavouritePeerIds(favourites.filter((fav: string) => fav !== id));
      }
    } catch (e) {
      AppLog.w(TAG, 'could not clear the favourite mark: %{public}s', messageOf(e));
    }

    const entry = this.bookEntryOf(id);
    if (entry !== undefined) {
      // A book with no guid cannot be addressed on the server; the local half above has already
      // run, so there is nothing more to delete and nothing to report.
      const guid = entry.guid ?? '';
      if (guid.length > 0) {
        const result = await deleteAddressBookPeers(guid, [id]);
        if (!result.success) {
          // The local half has already gone; say so rather than reloading into a list that looks
          // like it worked.
          promptAction.showToast({ message: result.message });
          this.reload();
          return;
        }
        // The server is the authority on what the book now holds, so the stored copy is fetched
        // again rather than edited in place.
        await syncAddressBook();
      }
    }
    promptAction.showToast({ message: $r('app.string.ab_remove_done') });
    this.reload();
    this.onPeerRemoved();
  }

  /**
   * Forget the password saved for a device.
   *
   * Two copies, exactly like the recent list: the core keeps one, and this app keeps its own under
   * a preferences key -- the second is the one a session actually sends. Clearing only one leaves a
   * reconnect that skips the prompt for a device whose password was just cleared.
   */
  private forgetPassword(peer: PeerRow): void {
    const id = idKey(peer.id);
    try {
      forgetPeerPassword(id);
    } catch (e) {
      AppLog.w(TAG, 'could not clear the core password: %{public}s', messageOf(e));
    }
    ConfigManager.getInstance().removePeerPassword(id).then(() => {
      promptAction.showToast({ message: $r('app.string.peer_password_forgotten') });
      this.reload();
    }).catch((e: Object) => {
      AppLog.w(TAG, 'could not clear the saved password: %{public}s', messageOf(e));
    });
  }

  /** The book entry an id lives in, so the delete can name the book the server expects. */
  private bookEntryOf(id: string): AbEntry | undefined {
    let book: AddressBook = {};
    try {
      book = loadAddressBook();
    } catch (e) {
      return undefined;
    }
    for (const entry of (book.ab_entries ?? [])) {
      for (const peer of (entry.peers ?? [])) {
        if (idKey(peer.id ?? '') === id) {
          return entry;
        }
      }
    }
    return undefined;
  }

  @Builder
  private buildEmptyState(icon: Resource, title: ResourceStr, hint: ResourceStr,
                          illustration?: Resource) {
    // The shared state, not this page's own: it used to be a card drawn here with its own padding,
    // type sizes and no symbol, which is why the same absence looked different from the remote tab's.
    EmptyState({ icon: icon, title: title, hint: hint, illustration: illustration })
  }
}

/** The presence event the core queues. */
interface OnlineEvent {
  name?: string;
  /** Ids that are online, comma separated. */
  onlines?: string;
  /** Ids that are not, comma separated. */
  offlines?: string;
}

// --- shaping ------------------------------------------------------------------

/**
 * A description of a thrown value.
 *
 * Not JSON.stringify: an Error's message and stack are not enumerable, so stringifying one yields
 * "{}" -- which is how a real failure here was once logged as nothing at all.
 */
function messageOf(e: Object): string {
  if (e instanceof Error) {
    return e.message;
  }
  const text = String(e);
  return text.length > 0 ? text : 'unknown error';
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

/** The tag list's first entry, standing for devices with no tags at all. */
const UNTAGGED = '__untagged__';
/** The tag row's leading entry, standing for "no tag filter". */
const ALL_TAGS = '__all__';
/** The tag row's second entry, standing for devices with no tags at all. */
const UNTAGGED_LABEL = '__untagged_label__';

/** The address book as a whole, in the shape the view needs. */
interface BookShape {
  groups: PeerGroup[];
  bookNames: string[];
  /** The tags across the books on screen, without duplicates. */
  tagNames: string[];
  tagColors: Record<string, string>;
}

/**
 * Reshape the stored book for display.
 *
 * Done once per load rather than inside the builders: a builder runs on every frame of a scroll,
 * and rebuilding this there would repeat the same work continuously.
 */
function shapeOf(book: AddressBook): BookShape {
  const groups: PeerGroup[] = [];
  const bookNames: string[] = [];
  const tagNames: string[] = [];
  const seenTag: Record<string, boolean> = {};
  const tagColors: Record<string, string> = {};
  const entries = book.ab_entries ?? [];

  for (let index = 0; index < entries.length; index++) {
    const entry = entries[index];
    const name = entry.name ?? '';
    bookNames.push(name);

    // The book's own tag definitions, which are what the filter offers and what carry colours.
    for (const tag of (entry.tags ?? [])) {
      if (tag.length > 0 && !seenTag[tag]) {
        seenTag[tag] = true;
        tagNames.push(tag);
      }
    }
    for (const tag of Object.keys(parseTagColors(entry.tag_colors))) {
      if (tag.length > 0 && !seenTag[tag]) {
        seenTag[tag] = true;
        tagNames.push(tag);
      }
    }
    const colors = parseTagColors(entry.tag_colors);
    for (const tag of Object.keys(colors)) {
      tagColors[tag] = argbToHex(colors[tag]);
    }

    const peers: PeerRow[] = [];
    for (const peer of (entry.peers ?? [])) {
      // An entry with no id cannot be connected to, so it is not a row.
      if ((peer.id ?? '').length > 0) {
        peers.push(rowOf(peer, index, PEER_SOURCE_BOOK));
      }
    }
    if (peers.length > 0) {
      groups.push({ name: name, peers: peers });
    }
  }
  return { groups: groups, bookNames: bookNames, tagNames: tagNames, tagColors: tagColors };
}

/**
 * Whether a device satisfies a tag selection.
 *
 * Union rather than intersection, and the untagged entry is folded in the same way the desktop
 * client folds it: selecting it alone finds the devices with no tags, and selecting it together
 * with real tags adds them to the result rather than narrowing it to nothing.
 */
function hitsTags(selected: string[], tags: string[]): boolean {
  if (selected.length === 0) {
    return true;
  }
  const untaggedSelected = selected.indexOf(UNTAGGED) >= 0;
  const realTags: string[] = [];
  for (const tag of selected) {
    if (tag !== UNTAGGED) {
      realTags.push(tag);
    }
  }
  if (tags.length === 0) {
    // A device with no tags is in the result only because the untagged entry was chosen.
    return untaggedSelected;
  }
  for (const tag of realTags) {
    if (tags.indexOf(tag) >= 0) {
      return true;
    }
  }
  return false;
}

/** The stored tag colours, as a map of name to a 32-bit integer. Parses leniently. */
function parseTagColors(json: string | undefined): Record<string, number> {
  if (!json || json.length === 0) {
    return {};
  }
  try {
    const parsed = JSON.parse(json) as Record<string, number>;
    return parsed ? parsed : {};
  } catch (e) {
    // A malformed colour map must not cost the whole book; the tags then fall back to derived
    // colours, which is what they would have had anyway.
    return {};
  }
}

/** A 32-bit ARGB integer as a colour string ArkUI accepts. */
function argbToHex(value: number): string {
  // `>>> 0` because the value arrives signed for anything with the top bit set, and a negative
  // number would render as an invalid colour rather than the intended one.
  const hex = (value >>> 0).toString(16).padStart(8, '0');
  return `#${hex}`;
}

/**
 * One device as a row, from whichever list it came from.
 *
 * The three lists read from three different stores, and each used to build its row itself. That is
 * why the same machine appeared as "大兴笔记本Aras2026" in the book and "174 361 862 1" in Recent:
 * the recent list only ever had this device's own record, and never looked the id up in the account
 * book it was already holding on the same screen. One constructor per store is an invitation for
 * exactly that, so there is one constructor for all of them, and the stores now differ only in the
 * fields they can supply.
 *
 * A row is always keyed by an id with the separators removed. The account sends ids grouped for
 * reading ("174 361 862 1") while the core's peer store uses the same id without the spaces, so an
 * unnormalised id both splits one device into two rows and makes the presence lookup miss it.
 */
function rowOf(peer: AbPeer, book: number, source: number, fallback?: StoredPeerInfo): PeerRow {
  const id = idKey(peer.id ?? fallback?.id ?? '');
  const alias = peer.alias ?? fallback?.alias ?? '';
  const hostname = peer.hostname ?? fallback?.hostname ?? '';
  // A book row's title is the account's own name for the device; the recent list has no such name
  // and shows the hostname instead. Reading the alias from either store first is what makes the
  // same device read the same way in both.
  const title = alias.length > 0 ? alias : (hostname.length > 0 ? hostname : id);
  let hasPassword = false;
  try {
    hasPassword = peerHasPassword(id);
  } catch (e) {
    hasPassword = false;
  }
  return {
    id: id,
    title: title,
    hostname: hostname,
    platform: peer.platform ?? fallback?.platform ?? '',
    hasPassword: hasPassword,
    tags: peer.tags ?? [],
    book: book,
    source: source
  };
}

/** The favourited devices, taken from the address book by id. */
function favouritesOf(book: AddressBook): PeerRow[] {
  const ids = loadFavouritePeerIds();
  if (ids.length === 0) {
    return [];
  }
  const rows: PeerRow[] = [];
  for (const rawId of ids) {
    const id = idKey(rawId);
    const found = findBookPeer(book, id);
    // A favourite can outlive its address-book entry -- the device may have been removed from the
    // account but not from this device's favourites -- so a missing one still gets a row rather
    // than being dropped silently.
    rows.push(found
      ? rowOf(found, -1, PEER_SOURCE_FAVOURITE)
      : rowOf({ id: id }, -1, PEER_SOURCE_FAVOURITE));
  }
  return rows;
}

/** Devices connected from this device, which the core keeps separately from the account. */
function recentOf(book: AddressBook): PeerRow[] {
  const rows: PeerRow[] = [];
  for (const peer of loadStoredPeers([])) {
    const id = idKey(peer.id ?? '');
    if (id.length === 0) {
      continue;
    }
    // The account's record for this id, when there is one. Its alias, hostname and platform are
    // the ones the address book shows, so using them here is what makes Recent agree with the
    // book instead of showing a number beside a machine that is named two tabs away.
    const known = findBookPeer(book, id);
    rows.push(rowOf(known ?? { id: id }, -1, PEER_SOURCE_RECENT, peer));
  }
  return rows;
}

/** A peer's address-book entry by id, or undefined when the book does not hold it. */
function findBookPeer(book: AddressBook, id: string): AbPeer | undefined {
  for (const entry of (book.ab_entries ?? [])) {
    for (const peer of (entry.peers ?? [])) {
      if (idKey(peer.id ?? '') === id) {
        return peer;
      }
    }
  }
  return undefined;
}
