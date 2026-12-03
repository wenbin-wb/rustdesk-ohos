/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { ChipGroup, ChipGroupItemOptions, promptAction } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  loadAddressBook, loadFavouritePeerIds, loadStoredPeers, queryOnlines, pollUiEvents,
  mayDrainEvents,
  peerHasPassword, AddressBook, AbPeer, StoredPeerInfo
} from '../platform/RustDeskBridge';
import { PeerTextDialog, applyAlias, readNote, writeNote } from './PeerTextDialog';
import { PeerCard, derivedTagColor } from './PeerCard';
import { EmptyState } from './ui/EmptyState';
import { bookDisplayName } from '../common/BookNames';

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
/** How often the queue is checked for the answer. Much shorter, since the answer is prompt. */
const EVENT_POLL_MS = 500;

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
}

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

@Component
export struct AddressBookTab {
  @Prop @Watch('onRevisionChanged') peersRevision: number = 0;

  /**
   * How much room to leave at the end of the list for the floating bar.
   *
   * Supplied by the page because it depends on the layout band: the bar is taller at the bottom of
   * a phone than it is on the side of a tablet. It is applied as a list content offset rather than
   * as padding on the container, so the list still runs to the screen edge and its content passes
   * under the bar.
   */
  @Prop contentBottomInset: number = 104;

  /**
   * How much room to leave at the start of the list for the title bar.
   *
   * Applied as a list content offset rather than as padding on the container, for the same reason
   * as the bottom inset: padding on the container holds the whole list below the bar, so nothing
   * ever passes beneath it and the bar's translucent material has nothing to blur. As a content
   * offset the list still reaches the top of the screen and its first rows slide under the bar as
   * soon as it scrolls, which is what the other two tabs do.
   */
  @Prop contentTopInset: number = 136;

  /**
   * The page's scroller, so the title bar can follow this list.
   *
   * A plain member, not a @Prop: it is a handle the page owns and hands over, not a value this
   * component reacts to. The title bar collapses according to how far its bound list has moved, and
   * this list is the one on screen when the address book tab is showing.
   */
  bookScroller: Scroller = new Scroller();

  onConnect: (targetId: string) => void = () => {};

  /**
   * The books, and which one is showing.
   *
   * Owned by the page rather than by this component, because the page's title bar shows the current
   * book's name and offers a chooser for it: two views of one piece of state, so it lives wherever
   * both can reach it. This component is still the one that reads the store and writes the list.
   */
  @Link bookNames: string[];
  @Link bookFilter: number;

  @State private groups: PeerGroup[] = [];
  @State private favourites: PeerRow[] = [];
  @State private recent: PeerRow[] = [];
  /**
   * Which list is showing.
   *
   * Owned by the page for the same reason the book selection is: the overflow menu in the title bar
   * offers the three lists, so it is a second view of this state.
   */
  @Link subTab: number;
  /**
   * The search text.
   *
   * Owned by the page, because the field itself is in the title bar: it shares the bar's collapse
   * with the title, and only the page can put it there.
   */
  @Link query: string;
  @State private signedIn: boolean = false;

  /** The tags in the books on screen, with the special untagged entry first. */
  @State private tagNames: string[] = [];
  /** Which tags are selected, as indices into {@link tagNames}. Empty means no tag filter. */
  @State private tagFilter: number[] = [];
  /** Whether the filter panel is up. */
  @State private sheetOpen: boolean = false;
  /**
   * The selections being made in the panel, applied only when the user confirms.
   *
   * Held apart from the live filters so closing the panel without confirming leaves the list as it
   * was. Editing the live values directly would make every tap take effect immediately and leave
   * nothing for a cancel to undo.
   */
  @State private draftBook: number = -1;
  @State private draftTags: number[] = [];
  /** Tag colours by name, from the account where it defines one and derived otherwise. */
  private tagColors: Record<string, string> = {};
  /**
   * Which devices the server reported as online.
   *
   * Keyed by id rather than stored on the rows, because the answer arrives separately from the
   * lists, and writing a flag into every row would rebuild the whole list on each poll.
   */
  @State private online: Record<string, boolean> = {};

  private onlineTimerId: number = -1;
  private eventTimerId: number = -1;
  private editDialog: CustomDialogController | null = null;
  @State private editTitle: ResourceStr = '';
  @State private editInitial: string = '';
  @State private editHint: ResourceStr = '';
  private editTargetId: string = '';
  private editIsNote: boolean = false;

  aboutToAppear(): void {
    this.reload();
    this.eventTimerId = setInterval(() => {
      this.drainEvents();
    }, EVENT_POLL_MS);
    this.onlineTimerId = setInterval(() => {
      this.askWhoIsOnline();
    }, ONLINE_POLL_MS);
  }

  aboutToDisappear(): void {
    if (this.onlineTimerId !== -1) {
      clearInterval(this.onlineTimerId);
      this.onlineTimerId = -1;
    }
    if (this.eventTimerId !== -1) {
      clearInterval(this.eventTimerId);
      this.eventTimerId = -1;
    }
  }

  onRevisionChanged(): void {
    this.reload();
  }

  /**
   * Read all three lists, then ask who is online.
   *
   * Each source is read in its own guarded step: they are separate calls into the core and any of
   * them can fail on its own, so one failing must not cost the other two -- and the log has to say
   * which one.
   */
  private reload(): void {
    try {
      const book: AddressBook = loadAddressBook();
      this.signedIn = (book.access_token ?? '').length > 0;
      const shape = shapeOf(book);
      this.groups = shape.groups;
      this.bookNames = shape.bookNames;
      this.tagNames = shape.tagNames;
      this.tagColors = shape.tagColors;
      // A filter that outlives the list it referred to would hide everything with nothing on
      // screen to explain why, so it is dropped when the books it indexed are gone.
      if (this.bookFilter >= this.bookNames.length) {
        this.bookFilter = this.bookNames.length > 1 ? 0 : -1;
      }
      if (this.tagFilter.some((i: number) => i > this.tagNames.length + 1)) {
        this.tagFilter = [];
      }
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'address book unreadable: %{public}s', messageOf(e));
    }
    try {
      this.favourites = favouritesOf();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'favourites unreadable: %{public}s', messageOf(e));
    }
    try {
      this.recent = recentOf();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'recent peers unreadable: %{public}s', messageOf(e));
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
      hilog.debug(DOMAIN, TAG, 'online query skipped: %{public}s', messageOf(e));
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
   * Read the core's queued events and apply the presence answer.
   *
   * The queue is shared with the remote-session page, which is why everything unrecognised is left
   * alone rather than discarded. The two screens are never on display at once, so neither can take
   * an event the other needed.
   */
  private drainEvents(): void {
    // Another screen is in front and owns the queue; see mayDrainEvents. Draining here would take
    // its events and discard them, which is what made a session lose status updates.
    if (!mayDrainEvents(EVENT_OWNER)) {
      return;
    }
    let events: string[] = [];
    try {
      events = pollUiEvents();
    } catch (e) {
      return;
    }
    for (const event of events) {
      if (event.indexOf('callback_query_onlines') < 0) {
        continue;
      }
      try {
        const parsed = JSON.parse(event) as OnlineEvent;
        // Rebuilt rather than merged, so a device that has gone offline since the last answer is
        // cleared instead of keeping its old state.
        const next: Record<string, boolean> = {};
        for (const id of splitIds(parsed.onlines)) {
          next[id] = true;
        }
        for (const id of splitIds(parsed.offlines)) {
          next[id] = false;
        }
        this.online = next;
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'could not read presence: %{public}s', messageOf(e));
      }
    }
  }

  private visibleGroups(): PeerGroup[] {
    const wanted = this.query.trim().toLowerCase();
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
    this.editInitial = peer.title;
    this.editHint = $r('app.string.address_book_rename_hint');
    this.showEditDialog();
  }

  private openNote(peer: PeerRow): void {
    this.editIsNote = true;
    this.editTargetId = peer.id;
    this.editTitle = $r('app.string.address_book_note');
    this.editInitial = '';
    this.editHint = $r('app.string.address_book_note_hint');
    try {
      this.editInitial = readNote(peer.id);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'could not read the note: %{public}s', messageOf(e));
    }
    this.showEditDialog();
  }

  /**
   * Open the edit dialog.
   *
   * The controller is rebuilt for each open so it captures the peer being edited; one long-lived
   * controller would keep whichever peer it was first given.
   */
  private showEditDialog(): void {
    this.editDialog = new CustomDialogController({
      builder: PeerTextDialog({
        title: this.editTitle,
        initial: this.editInitial,
        hint: this.editHint,
        onSubmit: (value: string) => {
          this.saveEdit(value);
        }
      }),
      // Without this the framework wraps the content in its own opaque container, which shows as
      // a white rim around the dialog.
      customStyle: true,
      autoCancel: true,
      alignment: DialogAlignment.Center
    });
    this.editDialog.open();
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
      hilog.error(DOMAIN, TAG, 'could not save: %{public}s', messageOf(e));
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
            this.query.length > 0 || this.activeFilters().length > 0
              ? $r('sys.symbol.magnifyingglass')
              : $r('sys.symbol.book'),
            this.query.length > 0 || this.activeFilters().length > 0
              ? $r('app.string.ab_no_match')
              : $r('app.string.ab_empty'),
            this.query.length > 0 || this.activeFilters().length > 0
              ? $r('app.string.ab_no_match_hint')
              : $r('app.string.ab_empty_hint')
          )
        }
      } else {
        // ListItemGroup gives the book headings. The spacing that separates the cards is set on
        // the GROUP, not on the List: List({ space }) only separates items sitting directly in the
        // list, so with every device inside a group it had no effect at all and the cards rendered
        // flush against each other as one continuous white block.
        ForEach(this.visibleGroups(), (group: PeerGroup) => {
          ListItemGroup({ header: this.buildGroupHeader(group.name), space: ROW_GAP })
            .backgroundColor(Color.Transparent)
            .borderRadius($r('app.float.radius_control'))
            .clip(false) {
            ForEach(group.peers, (peer: PeerRow) => {
              ListItem() {
                this.buildRow(peer)
              }
              // Slide a row leftwards to reveal its actions, which is how the platform expects
              // per-item actions to be offered and keeps them off the card itself.
              .swipeAction({ end: this.buildSwipeActions(peer) })
            }, (peer: PeerRow) => peer.id)
          }
        }, (group: PeerGroup) => group.name + ':' + group.peers.length)
      }
    }
    .width('100%')
    .height('100%')
    .scrollBar(BarState.Off)
    // Room for the large title, inside the list so the search field clears it at rest and then
    // scrolls under the bar -- the offset is to the first item what contentEndOffset is to the
    // last, and it keeps the list itself spanning the full height.
    .contentStartOffset(this.contentTopInset)
    // The cards carry their own background, so the list must not paint over the gaps between
    // them -- a list background here is what turned the spacing invisible.
    .backgroundColor(Color.Transparent)
    // Room for the floating bar, added INSIDE the list rather than by shrinking it. The list still
    // reaches the bottom of the screen, so cards scroll underneath the bar and its translucent
    // material has content to blur -- which is the whole point of a floating bar. Insetting the
    // container instead left the bar sitting over empty background, where it read as a solid band.
    .contentEndOffset(this.contentBottomInset)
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
    Search({ value: this.query, placeholder: $r('app.string.ab_search_hint') })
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
        this.query = value;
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
    Column() {
      // Only the address book has books and tags to filter by; favourites and recent devices come
      // from this device and carry neither. A book with no tags of its own has nothing to offer
      // here either, since the row would be just "all" and "untagged".
      if (this.subTab === TAB_ADDRESS_BOOK && this.filterableTags().length > 0) {
        Scroll() {
          Row({ space: $r('app.float.space_sm') }) {
            ForEach(this.tagChoiceLabels(), (label: string) => {
              Row({ space: 6 }) {
                Circle()
                  .width(10)
                  .height(10)
                  .fill(this.tagChoiceColor(label))
                  .flexShrink(0)
                Text(this.tagChoiceText(label))
                  .fontSize($r('app.float.font_body_small'))
                  .fontColor(this.isTagChosen(label)
                    ? $r('app.color.brand')
                    : $r('app.color.text_body'))
                  .maxLines(1)
              }
              .padding({ left: 12, right: 12, top: 7, bottom: 7 })
              .backgroundColor(this.isTagChosen(label)
                ? $r('app.color.bg_subtle')
                : $r('app.color.bg_card'))
              .borderRadius($r('app.float.radius_pill'))
              .onClick(() => {
                this.toggleTag(this.tagChoiceIndex(label));
              })
            }, (label: string) => label)
          }
          .padding({ left: 0, right: 0 })
        }
        .width('100%')
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .align(Alignment.Start)
      }
    }
    .width('100%')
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
              .fontColor($r('app.color.brand'))
            SymbolGlyph($r('sys.symbol.xmark'))
              .fontSize($r('app.float.font_caption'))
              .fontColor([$r('app.color.brand')])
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
            this.bookFilter = this.bookNames.length > 1 ? 0 : -1;
            this.tagFilter = [];
          })
      }
    }
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .width('100%')
    .align(Alignment.Start)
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
      this.bookFilter = this.bookNames.length > 1 ? 0 : -1;
      return;
    }
    this.tagFilter = this.tagFilter.filter((index: number) => index !== filter.index);
  }


  /** The actions revealed by sliding a row. */
  @Builder
  buildSwipeActions(peer: PeerRow) {
    Row() {
      this.buildSwipeButton($r('app.string.address_book_rename'), $r('app.color.brand'), () => {
        this.openRename(peer);
      })
      this.buildSwipeButton($r('app.string.address_book_note'), $r('app.color.text_secondary'), () => {
        this.openNote(peer);
      })
    }
    .height('100%')
  }

  @Builder
  buildSwipeButton(label: ResourceStr, color: Resource, action: () => void) {
    Text(label)
      .fontSize($r('app.float.font_caption'))
      .fontColor($r('app.color.text_on_brand'))
      .textAlign(TextAlign.Center)
      .width(76)
      .height('100%')
      .backgroundColor(color)
      .borderRadius($r('app.float.radius_control'))
      .margin({ left: 6 })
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
      subtitle: peer.hostname.length > 0 && peer.hostname !== peer.title
        ? `${peer.hostname} · ${peer.id}`
        : peer.id,
      platform: peer.platform,
      online: this.online[peer.id] === true,
      hasPassword: peer.hasPassword,
      tags: peer.tags,
      tagColors: this.tagColors,
      menuItems: this.peerMenu(peer),
      onConnect: () => {
        this.onConnect(peer.id);
      }
    })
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
      }
    ];
  }

  @Builder
  private buildEmptyState(icon: Resource, title: ResourceStr, hint: ResourceStr) {
    // The shared state, not this page's own: it used to be a card drawn here with its own padding,
    // type sizes and no symbol, which is why the same absence looked different from the remote tab's.
    EmptyState({ icon: icon, title: title, hint: hint })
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
        peers.push(rowOf(peer, index));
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
 * One address-book entry as a row.
 *
 * Every field is read through `?? ''`: the core omits empty fields from its JSON rather than
 * sending them empty, so any of these can be absent at runtime however the interface reads.
 */
function rowOf(peer: AbPeer, book: number): PeerRow {
  const id = peer.id ?? '';
  const alias = peer.alias ?? '';
  const hostname = peer.hostname ?? '';
  let hasPassword = false;
  try {
    hasPassword = peerHasPassword(id);
  } catch (e) {
    hasPassword = false;
  }
  return {
    id: id,
    title: alias.length > 0 ? alias : (hostname.length > 0 ? hostname : id),
    hostname: hostname,
    platform: peer.platform ?? '',
    hasPassword: hasPassword,
    tags: peer.tags ?? [],
    book: book
  };
}

/** The favourited devices, taken from the address book by id. */
function favouritesOf(): PeerRow[] {
  const ids = loadFavouritePeerIds();
  if (ids.length === 0) {
    return [];
  }
  const rows: PeerRow[] = [];
  const book = loadAddressBook();
  const entries = book.ab_entries ?? [];
  for (const id of ids) {
    let found: AbPeer | undefined = undefined;
    for (const entry of entries) {
      for (const peer of (entry.peers ?? [])) {
        if ((peer.id ?? '') === id) {
          found = peer;
          break;
        }
      }
      if (found) {
        break;
      }
    }
    // A favourite can outlive its address-book entry -- the device may have been removed from the
    // account but not from this device's favourites -- so a missing one still gets a row rather
    // than being dropped silently.
    rows.push(found ? rowOf(found, -1) : {
      id: id, title: id, hostname: '', platform: '', hasPassword: false, tags: [], book: -1
    });
  }
  return rows;
}

/** Devices connected from this device, which the core keeps separately from the account. */
function recentOf(): PeerRow[] {
  const rows: PeerRow[] = [];
  const peers: StoredPeerInfo[] = loadStoredPeers([]);
  for (const peer of peers) {
    const id = peer.id ?? '';
    if (id.length === 0) {
      continue;
    }
    const alias = peer.alias ?? '';
    const hostname = peer.hostname ?? '';
    let hasPassword = false;
    try {
      hasPassword = peerHasPassword(id);
    } catch (e) {
      hasPassword = false;
    }
    rows.push({
      id: id,
      title: alias.length > 0 ? alias : (hostname.length > 0 ? hostname : id),
      hostname: hostname,
      platform: peer.platform ?? '',
      hasPassword: hasPassword,
      // Recent devices come from this device's own store, which holds no tags and belongs to no
      // account book.
      tags: [],
      book: -1
    });
  }
  return rows;
}