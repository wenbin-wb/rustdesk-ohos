/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { AppLog } from '../common/AppLog';
import { CapsuleSegmentButtonV2, SegmentButtonV2Items } from '@kit.ArkUI';
import { ColorMetrics, LengthMetrics } from '@kit.ArkUI';
import { ActionBarButton, ActionBarStyle, HdsActionBar } from '@kit.UIDesignKit';
import { EmptyState } from '../components/ui/EmptyState';
import { Breakpoint, observeBreakpoint, maxContentWidth } from '../common/Breakpoint';
import { WindowInsets, windowInsets } from '../common/WindowInsets';
import {
  addFileTransferSession, readRemoteDir, readLocalDir, sendFiles,
  createDir, removeFile, removeDirAll, removeDir, renameFile, confirmOverrideFile, cancelJob,
  sessionClose, sessionStart, nextTransferJobId, getHomeDir,
} from '../platform/RustDeskBridge';
import { messageOf } from '../common/errors';
import { ConfigManager } from '../platform/ConfigStorage';
import { EventBus } from '../common/event-bus';
import { newUuid } from '../common/uuid';
import { common } from '@kit.AbilityKit';
import { FilePickerBridge } from '../platform/FilePickerBridge';
const DOMAIN = 0x0000;
const EVENT_OWNER = 'file-transfer';
const TAG = 'RustDeskFiles';

/** The core's FileType, from libs/base/protos/message.proto. */
const TYPE_DIR = 0;
const TYPE_DIR_LINK = 2;
const TYPE_DIR_DRIVE = 3;
const TYPE_FILE = 4;
const TYPE_FILE_LINK = 5;

/** Which side of the transfer a pane shows. */
const SIDE_REMOTE = 'remote';
const SIDE_LOCAL = 'local';

/** One entry in a listing, as the core describes it. */
interface FileEntry {
  entry_type: number;
  name: string;
  size: number;
  modified_time: number;
}

/** One directory listing, as the core sends or returns it. */
interface DirListing {
  /** Present on the core's `file_dir` event; names the job that produced this listing. */
  id?: number;
  path: string;
  entries: FileEntry[];
}

/** A directory delete whose scan has come back and is awaiting confirmation / file deletion. */
interface PendingDirDelete {
  id: number;
  path: string;
  isRemote: boolean;
  names: string[];
  done: number;
  failed: boolean;
  error: string;
}

/** What the core sends when it lists a directory on the peer. */
interface FileDirEvent {
  name?: string;
  is_local?: string;
  value?: string;
  /** Present on peer_info, which rides the same queue. */
  platform?: string;
}

/** What the core sends while a transfer runs. */
interface JobEvent {
  name?: string;
  id?: string;
  file_num?: string;
  speed?: string;
  finished_size?: string;
  err?: string;
  /** override_file_confirm: the path that already exists at the destination. */
  read_path?: string;
  /** override_file_confirm: which way the file is going. */
  is_upload?: string;
  /** override_file_confirm: whether the two copies are byte-identical, which makes the answer free. */
  is_identical?: string;
}

/** A running transfer, as the progress events describe it. */
interface TransferProgress {
  fileNum: number;
  speed: number;
  finished: number;
  text: string;
}

function isDirectory(entry: FileEntry): boolean {
  return entry.entry_type === TYPE_DIR || entry.entry_type === TYPE_DIR_LINK
    || entry.entry_type === TYPE_DIR_DRIVE;
}

/**
 * Join a directory and a name the way the receiving side writes paths.
 *
 * The separator belongs to whoever will read the path, not to whoever built it: a destination on a
 * Windows peer needs a backslash even though this device has never used one.
 */
function joinPath(directory: string, name: string, windows: boolean): string {
  const separator = windows ? '\\' : '/';
  if (directory.length === 0) {
    return name;
  }
  const trimmed = directory.endsWith(separator) || directory.endsWith('/') || directory.endsWith('\\')
    ? directory.substring(0, directory.length - 1)
    : directory;
  return trimmed + separator + name;
}

/** A size a person can read. */
function formatSize(bytes: number): string {
  if (bytes < 1024) {
    return bytes.toString() + ' B';
  }
  const units: string[] = ['KB', 'MB', 'GB', 'TB'];
  let value = bytes / 1024;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value = value / 1024;
    unit += 1;
  }
  return value.toFixed(1) + ' ' + units[unit];
}

/**
 * Move files between this device and a peer.
 *
 * A file transfer is its own session rather than a mode of a desktop session -- the core opens a
 * second connection with its own id -- so this page owns its own session from start to finish and
 * nothing here is shared with the remote desktop.
 *
 * One listing at a time rather than two side by side. A phone has room for one, the original
 * client's own mobile layout shows one, and two panes at half width each would show less of both
 * without showing more of anything: the transfer is chosen from whichever side is on screen and
 * sent to the other.
 */
@ComponentV2
export struct FileTransferPage {
  @Param targetId: string = '';
  @Param password: string = '';
  /**
   * Whether to keep the password once the peer has accepted it.
   *
   * Handed in rather than decided here: the user ticks the box in the shared password dialog, and
   * a transfer can also start with a password already in the store, in which case there is nothing
   * to ask. See rememberAcceptedPassword.
   */
  @Param rememberPassword: boolean = true;
  @Event onExit: () => void = () => {};

  // The window's avoid areas, in px, from the shared V2 store EntryAbility publishes into. The
  // window is laid out full screen, so the framework does not inset anything and this page has to
  // keep the path bar clear of the status bar itself. See safeTop/safeBottom.
  @Local private insets: WindowInsets = windowInsets();

  /** Whether the transfer's connection has ended, so the page says so instead of looking busy. */
  @Local private sessionEnded: boolean = false;
  /** The core's handle for this transfer. */
  @Local private sessionId: string = '';
  /** Which side is on screen. */
  @Local side: string = SIDE_REMOTE;
  @Local path: string = '';
  @Local entries: FileEntry[] = [];
  @Local selected: string[] = [];
  @Local progress: TransferProgress | null = null;
  @Local status: ResourceStr = '';
  /** Whether the line above is a failure, which is coloured and which a routine update must not hide. */
  @Local statusIsError: boolean = false;
  @Local busy: boolean = false;
  /** The name sheet: what it is for, and what it starts with. */
  @Local private nameSheetOpen: boolean = false;
  @Local private nameSheetTitle: ResourceStr = '';
  @Local private nameInput: string = '';
  /** The entry being renamed, or null when the sheet is making a new folder. */
  private renameTarget: FileEntry | null = null;

  /** The window's width band, which decides how wide this page may be. */
  @Local private breakpoint: Breakpoint = Breakpoint.Sm;
  private stopObservingBreakpoint: () => void = () => {};
  private started: boolean = false;
  /**
   * The job id for the transfer being sent, taken from the core when it starts.
   *
   * Every operation names the job it belongs to, and the counter lives in the core rather than
   * here, so the id is asked for once per transfer rather than counted locally.
   */
  /** The peer's platform, which decides how a destination path is written. */
  private peerPlatform: string = '';
  /** Where each side was last looking, so switching back returns there rather than to the root. */
  private remotePath: string = '';
  /**
   * A "pick from device" was waiting for the peer's directory to arrive.
   *
   * The picker needs a destination, and the destination is the remote pane's directory -- which is
   * empty until the peer has answered once. Instead of failing the user's tap, the pick is held and
   * resumed when that first listing arrives.
   */
  private pendingPick: boolean = false;
  private localPath: string = '';
  /** Whether the accepted password has already been written, so a second connection does not repeat it. */
  private passwordRemembered: boolean = false;
  /**
   * The jobs handed to the core that have not reported done or error yet.
   *
   * Sending several files at once creates one job each, and every event names its job. Held as a
   * set so a completion can be told apart from the run finishing: the first `job_done` used to end
   * the whole transfer, so a three-file send reported "done" with two files still in flight.
   */
  private pendingJobs: Set<number> = new Set();
  /**
   * Job ids whose late events must be ignored.
   *
   * A cancellation races with events already queued by the core, so a late `job_done` / `job_error`
   * for one of these must not rename the result or clear a newer run's pending set. The id of a
   * finished directory delete joins too: its RemoveDir step can answer under the same id. Kept for
   * the page's lifetime because one job can still have several queued completions (one per file).
   */
  private ignoredJobIds: Set<number> = new Set();
  /**
   * The directory delete waiting to continue after the core's scan.
   *
   * `removeDirAll` only asks the core to enumerate the directory; the actual deletion is driven by
   * this page from the scanned list. Held apart from pendingJobs because nothing is transferred here.
   */
  private pendingDirDelete: PendingDirDelete | null = null;

  aboutToAppear(): void {
    this.openSession();
    // Through the shared bus rather than a queue of its own: two pages reading one queue take
    // each other's events, and this one shares it with the session and the address book.
    EventBus.getInstance().subscribe(EVENT_OWNER, (event: string) => this.handleEvent(event));
    // The page is a full screen of its own, so nothing above it decides its width.
    this.stopObservingBreakpoint = observeBreakpoint(this.getUIContext(), (bp: Breakpoint) => {
      this.breakpoint = bp;
    });
  }

  aboutToDisappear(): void {
    EventBus.getInstance().unsubscribe(EVENT_OWNER);
    this.stopObservingBreakpoint();
    this.closeSession();
  }

  /**
   * Open the transfer.
   *
   * Its own session id, because the core keys everything by one and this is a different connection
   * from any desktop session that may be running.
   */
  private openSession(): void {
    if (this.started) {
      return;
    }
    this.started = true;
    this.sessionId = this.newSessionId();
    try {
      const err = addFileTransferSession(this.sessionId, this.targetId, this.password);
      if (err.length > 0) {
        AppLog.e(TAG, 'could not open the transfer: %{public}s', err);
        this.fail($r('app.string.files_error_open'));
        return;
      }
      // Creating a session only registers it; the connection is opened by starting it. Without this
      // the page waited for a peer that had never been dialled -- it could never come up.
      const startErr = sessionStart(this.sessionId, this.targetId);
      if (startErr.length > 0) {
        AppLog.e(TAG, 'could not start the transfer: %{public}s', startErr);
        this.fail($r('app.string.files_error_open'));
        return;
      }
      this.status = $r('app.string.files_status_connecting');
      // Start the local side at the directory the core writes to, so switching to it before a
      // transfer has somewhere real to open. An empty path is not a directory.
      this.localPath = getHomeDir();
      // Nothing is asked for here. The peer sends its own home directory when the transfer
      // connection comes up -- the client is told where to start rather than guessing, which
      // matters because there is no path that means "home" in the protocol: an empty one is
      // rejected outright, and '/' is the wrong answer on a Windows peer. Asking for '/' here
      // would either fail or open the wrong place.
      this.status = $r('app.string.files_status_loading');
    } catch (e) {
      AppLog.e(TAG, 'could not open the transfer: %{public}s', messageOf(e));
      this.fail($r('app.string.files_error_open'));
    }
  }

  private closeSession(): void {
    if (!this.started || this.sessionId.length === 0) {
      return;
    }
    this.started = false;
    try {
      sessionClose(this.sessionId);
    } catch (e) {
      // The session is going away either way.
    }
    // Cleared, not just closed: the id is what every later bridge call is keyed on, and a pick
    // resuming from the system modal would otherwise send files to a session that is gone.
    this.sessionId = '';
    this.pendingDirDelete = null;
  }

  /** A fresh session id; see newUuid. */
  private newSessionId(): string {
    return newUuid();
  }

  private fail(message: ResourceStr): void {
    this.status = message;
    this.statusIsError = true;
    this.busy = false;
  }

  /**
   * Keep the password the peer has just accepted.
   *
   * Called from `peer_info`, which is the first thing the peer sends once the login has succeeded
   * -- so this is the first instant at which the password is known to be right. Storing it at the
   * dialog instead is what left a typo in the store, and the connect flow reads its password from
   * there, so the next attempt used the typo rather than asking.
   *
   * Not promised: the peer answers once per connection, so this runs once. The flag stops a
   * reconnect from writing the same value again.
   */
  private rememberAcceptedPassword(): void {
    if (this.passwordRemembered || !this.rememberPassword) {
      return;
    }
    this.passwordRemembered = true;
    const password = this.password;
    const id = this.targetId.replace(/\s+/g, '');
    if (password.length === 0 || id.length === 0) {
      return;
    }
    ConfigManager.getInstance().savePeerPassword(id, password).catch((e: Object) => {
      AppLog.w(TAG, 'could not store the peer password: %{public}s', messageOf(e));
    });
  }

  /** A routine status update. It does not paint over a failure the user has not acted on yet. */
  private setStatus(message: ResourceStr): void {
    if (this.statusIsError) {
      return;
    }
    this.status = message;
  }

  /**
   * A routine status update that also ends the previous failure.
   *
   * `setStatus` deliberately keeps a failure on screen until something clears it, so two kinds of
   * new activity need this one instead: the user opening another folder, and a transfer the peer
   * has accepted. Otherwise a single failed transfer left its red line under every later, working
   * folder -- the page said the last thing had failed while the current thing was fine.
   */
  private setStatusAfterAction(message: ResourceStr): void {
    this.statusIsError = false;
    this.status = message;
  }

  /**
   * Take one event from the bus, and say whether it was this page's.
   *
   * Returning false lets the next subscriber see it: the session's pointer data and the address
   * book's presence answers share this queue, and a page that swallowed everything would starve
   * them.
   */
  private handleEvent(event: string): boolean {
    // The plain status events come before the JSON parse, because they are not JSON and the parse
    // is what used to throw them away. `close` is the one that matters: the peer's end of the
    // transfer is gone, and this page went on showing "loading" over a connection that had already
    // ended. A session says so and offers to reconnect; a transfer cannot be resumed the same way,
    // so the honest answer is to say it ended and leave.
    if (event === 'close') {
      this.sessionEnded = true;
      this.busy = false;
      if (this.pendingDirDelete !== null) {
        this.ignoredJobIds.add(this.pendingDirDelete.id);
      }
      this.pendingDirDelete = null;
      this.pendingJobs.forEach((jobId: number) => {
        this.ignoredJobIds.add(jobId);
      });
      this.pendingJobs.clear();
      this.progress = null;
      this.status = $r('app.string.files_session_ended');
      this.statusIsError = true;
      return true;
    }
    let parsed: FileDirEvent;
    try {
      parsed = JSON.parse(event) as FileDirEvent;
    } catch (e) {
      return false;
    }
    // JSON.parse succeeds on "null", on numbers and on bare strings, and reading a field off null
    // throws -- out of the bus's delivery loop, abandoning every remaining event in the batch.
    if (parsed === null || typeof parsed !== 'object') {
      return false;
    }
    if (parsed.name === 'peer_info') {
      // Needed before anything is sent: the destination path is written the way the peer writes
      // paths, and a Windows peer needs backslashes this device would never produce.
      this.peerPlatform = parsed.platform ?? '';
      // The same event is the first proof the password was accepted: the peer only describes
      // itself once the login has gone through. That makes it this page's equivalent of the
      // session's first frame, and the only correct moment to keep the password.
      this.rememberAcceptedPassword();
      return true;
    }
    if (parsed.name === 'file_dir') {
      const json = parsed.value ?? '';
      const listing = this.parseListing(json);
      // A scan requested by confirmDelete is not a navigation: do not replace the current pane's
      // listing with the contents of the directory being deleted.
      if (listing !== null && this.pendingDirDelete !== null
        && listing.id === this.pendingDirDelete.id) {
        this.askScannedDirDelete(listing);
        return true;
      }
      this.applyRemoteListing(json);
      return true;
    }
    if (parsed.name === 'job_progress' || parsed.name === 'job_done' || parsed.name === 'job_error') {
      this.applyJobEvent(parsed as JobEvent);
      return true;
    }
    if (parsed.name === 'override_file_confirm') {
      this.askOverride(parsed as JobEvent);
      return true;
    }
    // Not this page's: a pointer position, a presence answer, a status line.
    return false;
  }

  /**
   * A file the transfer would overwrite: ask.
   *
   * The core holds the job open until it is answered -- no answer means the transfer never starts
   * and never fails either, which is what happened before this existed: the event was raised and
   * nothing on this side was listening for it. Identical copies are answered without asking, since
   * there is nothing for the user to decide and a prompt per identical file would be worse than the
   * overwrite.
   */
  private askOverride(event: JobEvent): void {
    const actId = Number(event.id ?? '0');
    const fileNum = Number(event.file_num ?? '0');
    const isUpload = event.is_upload === 'true';
    const path = event.read_path ?? '';
    // The peer's path, so cut on either separator: a Windows peer names it with backslashes and
    // the name shown to the user should not carry the whole directory.
    const cut = Math.max(path.lastIndexOf('/'), path.lastIndexOf('\\'));
    const name = cut >= 0 ? path.substring(cut + 1) : path;

    if (event.is_identical === 'true') {
      // Same bytes on both sides: skipping writes nothing and leaves the file correct.
      this.answerOverride(actId, fileNum, false, true, isUpload);
      return;
    }

    AlertDialog.show({
      title: $r('app.string.files_override_title'),
      message: name.length > 0
        ? $r('app.string.files_override_body', name)
        : $r('app.string.files_override_body_generic'),
      primaryButton: {
        value: $r('app.string.files_override_skip'),
        action: () => {
          this.answerOverride(actId, fileNum, false, false, isUpload);
        }
      },
      secondaryButton: {
        value: $r('app.string.files_override_replace'),
        fontColor: $r('app.color.danger'),
        action: () => {
          this.answerOverride(actId, fileNum, true, false, isUpload);
        }
      },
      cancel: () => {
        // Dismissed without answering: skip rather than leave the job waiting forever.
        this.answerOverride(actId, fileNum, false, false, isUpload);
      }
    });
  }

  /**
   * Answer the peer's overwrite question, or drop it if the transfer is gone.
   *
   * The dialog outlives the page: it is a system dialog, so the user can answer it after backing
   * out of the transfer, and by then closeSession has blanked the id. Every one of the three
   * answers used to read `this.sessionId` at the moment it was tapped, so a late answer went to
   * the core keyed on an empty id -- silently doing nothing while the peer waited.
   */
  private answerOverride(actId: number, fileNum: number, needOverride: boolean,
                         remember: boolean, isUpload: boolean): void {
    if (this.sessionId.length === 0) {
      return;
    }
    confirmOverrideFile(this.sessionId, actId, fileNum, needOverride, remember, isUpload);
  }

  /**
   * Take a listing the peer sent.
   *
   * The core reports which side it belongs to, and this page only ever asks for the remote one --
   * the local side is answered synchronously -- so a listing that says otherwise is ignored rather
   * than shown in the wrong pane.
   */
  private applyRemoteListing(json: string): void {
    const listing = this.parseListing(json);
    if (listing === null) {
      // The read is over even though the answer was unusable, so the page must stop saying it is
      // waiting. `busy` is what disables every button and switches the empty list to "loading";
      // returning here with it still set left the page stuck on a spinner with no way to act,
      // and no message, because nothing else clears it. `fail` rather than `setStatus`, because
      // this is a failure and the line is coloured as one.
      this.fail($r('app.string.files_status_read_failed'));
      return;
    }
    this.remotePath = listing.path;
    // A pick that was waiting for this listing can go ahead now.
    if (this.pendingPick) {
      this.pendingPick = false;
      this.pickAndSend();
      return;
    }
    if (this.side === SIDE_REMOTE) {
      this.path = listing.path;
      this.entries = listing.entries;
    }
    this.busy = false;
    // The folder opened. Whether the previous attempt failed is no longer what the user is
    // looking at, so this clears the error rather than being swallowed by it.
    this.setStatusAfterAction($r('app.string.files_status_ready'));
  }

  private parseListing(json: string): DirListing | null {
    if (json.length === 0) {
      return null;
    }
    try {
      const parsed = JSON.parse(json) as DirListing;
      if (parsed === null || !Array.isArray(parsed.entries)) {
        return null;
      }
      return parsed;
    } catch (e) {
      AppLog.w(TAG, 'a listing could not be read');
      return null;
    }
  }

  private applyJobEvent(event: JobEvent): void {
    // Which job this is. The core sends one id per transfer and every event names it, so a page
    // that hands over several files at once has to tell them apart -- see pendingJobs.
    const jobId = Number(event.id ?? '0');
    if (this.ignoredJobIds.has(jobId)) {
      // Already cancelled: ignore every late event for this job.
      return;
    }
    if (this.pendingDirDelete !== null && jobId === this.pendingDirDelete.id) {
      // A directory delete has its own counting: the generic last-job path would reload after the
      // first file and would report "transfer finished" for a deletion.
      if (event.name === 'job_done' || event.name === 'job_error') {
        const pending = this.pendingDirDelete;
        pending.done += 1;
        if (event.name === 'job_error') {
          pending.failed = true;
          if (pending.error.length === 0) {
            pending.error = event.err ?? '';
          }
        }
        // Every file got a response (success or error) -- settle only then, so an error does not
        // leave the rest of the job's completions to fall into the transfer path and overwrite it.
        this.settleDirDelete();
      }
      return;
    }
    if (event.name === 'job_progress') {
      // Another job's numbers are not this page's to show; the one place progress is drawn holds
      // a single transfer.
      if (!this.pendingJobs.has(jobId)) {
        return;
      }
      const fileNum = Number(event.file_num ?? '0');
      const speed = Number(event.speed ?? '0');
      const finished = Number(event.finished_size ?? '0');
      const text = fileNum.toString() + '  ' + formatSize(finished);
      // The same object, and the same string, are left alone.
      //
      // Assigning on every progress event replaces the state object even when nothing visible
      // changed, and ArkUI re-runs every builder that reads it -- the listing included -- several
      // times a second for a transfer that is still on the same file. The text is what the bar
      // draws, so it is the gate: when it has not changed, there is nothing to redraw.
      //
      // A nested field cannot be mutated instead (@Local watches the reference, not its fields),
      // so the assignment stays; what goes away is the redundant one.
      if (this.progress !== null && this.progress.text === text) {
        return;
      }
      this.progress = {
        fileNum: fileNum,
        speed: speed,
        finished: finished,
        text: text
      };
      return;
    }
    // Done and error both end that job, and both leave the listing on screen; only the error has
    // anything to say about it.
    this.pendingJobs.delete(jobId);
    if (event.name === 'job_error') {
      // A failure ends the run for the user's purposes: the rest may still be going, but saying
      // "transferring" over a failure hides the one thing they need to read. The remaining jobs
      // are forgotten so their completions do not reopen the progress line.
      this.pendingJobs.clear();
      this.busy = false;
      this.progress = null;
      this.fail((event.err ?? '').length > 0
        ? (event.err as ResourceStr)
        : $r('app.string.files_error_transfer'));
      return;
    }
    // A completion is only the end of the run when it was the last job.
    if (this.pendingJobs.size > 0) {
      return;
    }
    this.busy = false;
    this.progress = null;
    this.setStatusAfterAction($r('app.string.files_status_done'));
    this.selected = [];
    this.reload();
  }

  /** Ask the peer for a directory. */
  private askRemote(path: string): void {
    if (this.sessionId.length === 0) {
      return;
    }
    // A folder the user just opened is a new action, so whatever failed last no longer describes
    // what is on screen.
    this.setStatusAfterAction($r('app.string.files_status_loading'));
    this.busy = true;
    readRemoteDir(this.sessionId, path, true);
  }

  /** Show a side, reading it if it has not been read yet. */
  private showSide(side: string): void {
    this.side = side;
    this.selected = [];
    if (side === SIDE_REMOTE) {
      this.path = this.remotePath;
      // Only ever a path the peer has sent us. A session that has not been told one yet has
      // nothing to ask for, and the listing arrives on its own.
      if (this.remotePath.length > 0) {
        this.askRemote(this.remotePath);
      }
    } else {
      this.path = this.localPath;
      this.loadLocal(this.localPath);
    }
  }

  /**
   * Read a local directory.
   *
   * Synchronous, unlike the remote one: the core answers a local listing straight away and a remote
   * one over the wire, which is why only one of the two has an event to wait for.
   */
  private loadLocal(path: string): void {
    if (this.sessionId.length === 0) {
      return;
    }
    const listing = this.parseListing(readLocalDir(this.sessionId, path, true));
    if (listing === null) {
      this.fail($r('app.string.files_error_local'));
      return;
    }
    this.localPath = listing.path;
    this.path = listing.path;
    this.entries = listing.entries;
    // A folder that opened is a successful action; see setStatusAfterAction.
    this.setStatusAfterAction($r('app.string.files_status_ready'));
  }

  private reload(): void {
    this.statusIsError = false;
    if (this.side === SIDE_REMOTE) {
      this.askRemote(this.remotePath);
    } else {
      this.loadLocal(this.localPath);
    }
  }

  /**
   * The separator a path is written with.
   *
   * Read from the path rather than assumed: a Windows peer names its files with backslashes and
   * this device never does, so anything that cuts or joins a remote path has to use the peer's
   * separator. Cutting on a slash through "C:\Users\me" finds nothing and the browser cannot
   * leave the directory it opened in.
   */
  private separatorOf(path: string): string {
    return path.indexOf('\\') >= 0 ? '\\' : '/';
  }

  /** Go up one level. The core reports a path that is already normalised, so the parent is a cut. */
  private goUp(): void {
    const sep = this.separatorOf(this.path);
    const trimmed = this.path.replace(/[\\/]+$/, '');
    const cut = trimmed.lastIndexOf(sep);
    if (cut <= 0) {
      // At the root. On Windows the root is a drive, and there is nowhere above it here.
      return;
    }
    // "C:\" is a drive and not a directory to open, so a cut that would leave a bare drive stops.
    if (sep === '\\' && cut === 2 && trimmed.length > 2) {
      this.open(trimmed.substring(0, 3));
      return;
    }
    this.open(trimmed.substring(0, cut));
  }

  private open(path: string): void {
    this.selected = [];
    if (this.side === SIDE_REMOTE) {
      this.askRemote(path);
    } else {
      this.loadLocal(path);
    }
  }

  /** Enter a directory, or select a file. */
  private activate(entry: FileEntry): void {
    if (isDirectory(entry)) {
      this.open(joinPath(this.path, entry.name, this.separatorOf(this.path) === '\\'));
      return;
    }
    const at = this.selected.indexOf(entry.name);
    if (at >= 0) {
      this.selected = this.selected.filter((n: string) => n !== entry.name);
    } else {
      const next = this.selected.slice();
      next.push(entry.name);
      this.selected = next;
    }
  }

  /**
   * Send the selection to the other side.
   *
   * One job per entry, each with a job id of its own, carrying the entry's full path and a
   * destination that already includes its own name. See the bridge's sessionSendFiles for what
   * each parameter means -- an earlier version of this passed the directory and the entry's
   * position in the listing instead, which is what the core does not take.
   */
  private transfer(): void {
    if (this.selected.length === 0 || this.busy) {
      return;
    }
    const destination = this.otherSidePath();
    if (destination.length === 0) {
      this.fail($r('app.string.files_error_no_target'));
      return;
    }
    let sent = 0;
    for (const name of this.selected) {
      let entry: FileEntry | null = null;
      for (let i = 0; i < this.entries.length; i++) {
        if (this.entries[i].name === name) {
          entry = this.entries[i];
          break;
        }
      }
      if (entry === null) {
        continue;
      }
      // One job per entry, with its own id from the core's counter. What is sent is the entry's own
      // full path and a destination that already includes its name -- not the directory it came
      // from and a position within it, which is what this used to pass and would have sent the
      // wrong thing entirely.
      const jobId = nextTransferJobId();
      // Remembered so `job_done` can tell which one finished: several jobs are handed over in one
      // go, and the first completion used to end the whole transfer -- a three-file send reported
      // "done" while two were still going, and the progress line it cleared belonged to another
      // job.
      this.pendingJobs.add(jobId);
      // The path the core is handed is read on this side, so it takes this side's separator:
      // a Windows peer does not make the phone's own filesystem use backslashes. The destination
      // belongs to the other pane, so that is the one that follows the peer.
      const sourceIsWindows = this.separatorOf(this.path) === '\\';
      const destinationIsWindows = this.side === SIDE_LOCAL && this.peerIsWindows();
      sendFiles(
        this.sessionId,
        jobId,
        joinPath(this.path, entry.name, sourceIsWindows),
        joinPath(destination, entry.name, destinationIsWindows),
        0,
        true,
        this.side === SIDE_REMOTE,
        isDirectory(entry)
      );
      sent += 1;
    }
    if (sent === 0) {
      // Nothing was handed to the core -- the selection no longer matched the listing. Marking the
      // page busy here would leave it busy forever, since no job exists to report a completion.
      this.fail($r('app.string.files_error_transfer'));
      return;
    }
    this.busy = true;
    this.progress = { fileNum: sent, speed: 0, finished: 0, text: sent.toString() };
    // Handed over, so the ticks have done their job; leaving them on invites sending it twice.
    this.selected = [];
    this.setStatusAfterAction($r('app.string.files_status_transferring'));
  }

  /**
   * Stop every transfer job this page started.
   *
   * One "cancel" for the whole run: the bar's other buttons are disabled while a transfer is in
   * flight and leaving the page closes the transfer session, so nothing short of this could stop
   * a large or wrong transfer. The core tells the peer to stop and drops the job; an event that
   * was already queued for one of these ids is filtered by ignoredJobIds in applyJobEvent.
   */
  private cancelTransfers(): void {
    if (this.sessionId.length === 0 || this.pendingJobs.size === 0) {
      return;
    }
    this.pendingJobs.forEach((jobId: number) => {
      this.ignoredJobIds.add(jobId);
      cancelJob(this.sessionId, jobId);
    });
    this.pendingJobs.clear();
    this.progress = null;
    this.busy = false;
    this.setStatusAfterAction($r('app.string.files_status_cancelled'));
  }

  /**
   * Pick files through the system picker and send them to the other side.
   *
   * The picker is the only way to reach anything outside this app's own directory, and what it
   * hands back is a path the transfer can use directly. Sending happens after the pick returns, so
   * the destination is whatever the other pane is showing at that moment.
   */
  private async pickAndSend(): Promise<void> {
    // The picker is a modal of the system's: the page can be torn down while it is up -- the user
    // backs out, the session drops -- and this would then resume against a session that is gone.
    // Checked before and after the await, since the wait is the whole window.
    if (this.sessionId.length === 0) {
      return;
    }
    // Always local to remote, whatever pane is open.
    //
    // The picker only ever returns files from this device -- it cannot see the peer's file system
    // -- so the transfer is local to remote by definition. `isRemote` means "the direction is
    // remote to local" in the core's terms, so it is false here regardless of `this.side`.
    //
    // The destination is the remote pane's directory. It used to be `otherSidePath()`, which is the
    // local directory when the local pane is open -- and the local side has no way to receive, so
    // the transfer would have gone nowhere or, worse, overwritten a local file with itself.
    let destination = this.remotePath;
    if (destination.length === 0) {
      // Nothing has asked the peer for a directory yet. Ask for the root and come back once it
      // arrives, rather than failing: the user pressed "add from device" on a page they have only
      // just opened, and "the peer has not opened this folder" is not something they can act on.
      this.pendingPick = true;
      this.askRemote('');
      this.setStatus($r('app.string.files_status_loading'));
      return;
    }
    let uris: string[] = [];
    try {
      // The picker needs the ability context, and this page only has the UI context.
      const context = getContext(this) as common.UIAbilityContext;
      uris = await new FilePickerBridge(context).pickFiles();
    } catch (e) {
      AppLog.w(TAG, 'file picker unavailable: %{public}s', messageOf(e));
      this.fail($r('app.string.files_pick_failed'));
      return;
    }
    // Back from the modal: the page may have gone while it was open.
    if (this.sessionId.length === 0) {
      return;
    }
    if (uris.length === 0) {
      // Cancelled. Not an error, and saying so would be noise.
      return;
    }
    let sent = 0;
    for (const uri of uris) {
      const name = this.fileNameOf(uri);
      if (name.length === 0) {
        continue;
      }
      // The picked path is already absolute and on this device; the destination is the remote
      // pane's directory plus the picked file's own name. Tracked like any other job, or the run
      // would never be seen to finish.
      const jobId = nextTransferJobId();
      this.pendingJobs.add(jobId);
      sendFiles(this.sessionId, jobId, uri,
        joinPath(destination, name, this.peerIsWindows()), 0, false, false, false);
      sent += 1;
    }
    if (sent === 0) {
      return;
    }
    this.busy = true;
    this.progress = { fileNum: sent, speed: 0, finished: 0, text: sent.toString() };
    this.setStatusAfterAction($r('app.string.files_status_transferring'));
  }

  /** A picked URI's last path segment. */
  private fileNameOf(uri: string): string {
    const cut = Math.max(uri.lastIndexOf('/'), uri.lastIndexOf('\\'));
    return cut >= 0 ? uri.substring(cut + 1) : uri;
  }

  /**
   * Whether the peer names its paths the Windows way.
   *
   * The destination path is built for the peer, so it has to be the peer's separator and not this
   * device's. Read from the peer info rather than assumed, and defaulting to the Unix form, which
   * is what a peer that has not said anything is more likely to be.
   */
  private peerIsWindows(): boolean {
    return this.peerPlatform.toLowerCase().startsWith('win');
  }

  /** What can be done to one entry. */
  private entryMenu(entry: FileEntry): MenuElement[] {
    return [
      {
        value: $r('app.string.files_rename'),
        action: () => {
          this.renameTarget = entry;
          this.nameInput = entry.name;
          this.nameSheetTitle = $r('app.string.files_rename');
          this.nameSheetOpen = true;
        }
      },
      {
        value: $r('app.string.files_delete'),
        action: () => {
          this.confirmDelete(entry);
        }
      }
    ];
  }

  /**
   * Ask before deleting.
   *
   * A file goes by its full path and its position in the listing -- the position is how the core
   * names an entry on the wire. A directory goes by path alone, because the core scans it first and
   * removes it only once the front end confirms, and this is the first half of that.
   */
  private confirmDelete(entry: FileEntry): void {
    if (this.pendingDirDelete !== null) {
      // One directory delete at a time: its scan id drives the count and this page has state for
      // only one of them.
      return;
    }
    const index = this.entries.indexOf(entry);
    if (index < 0) {
      return;
    }
    AlertDialog.show({
      title: $r('app.string.files_delete'),
      message: entry.name,
      primaryButton: {
        value: $r('app.string.common_cancel'),
        action: () => {}
      },
      secondaryButton: {
        value: $r('app.string.common_confirm'),
        action: () => {
          const isRemote = this.side === SIDE_REMOTE;
          // Deleting acts on the pane on screen, so its delimiter is the path's own, never the
          // peer's; an OHOS path joined with a backslash is not a path at all.
          const full = joinPath(this.path, entry.name, this.separatorOf(this.path) === '\\');
          if (isDirectory(entry)) {
            const jobId = nextTransferJobId();
            this.pendingDirDelete = {
              id: jobId, path: '', isRemote: isRemote, names: [], done: 0, failed: false, error: ''
            };
            this.busy = true;
            this.setStatusAfterAction($r('app.string.files_status_deleting'));
            removeDirAll(this.sessionId, jobId, full, isRemote, true);
          } else {
            removeFile(this.sessionId, nextTransferJobId(), full, index, isRemote);
          }
          this.selected = [];
        }
      },
      cancel: () => {}
    });
  }

  /**
   * The core has scanned the directory. Ask once more with the real count, then delete the files.
   *
   * The first dialog (confirmDelete) cannot know how many entries there are. This one is the
   * bridge's "confirm the files in this directory" step: without it the scan was the last thing
   * that ever happened and the delete job was left pending forever.
   */
  private askScannedDirDelete(listing: DirListing): void {
    const pending = this.pendingDirDelete;
    if (pending === null) {
      return;
    }
    pending.path = listing.path;
    pending.names = listing.entries.map((entry: FileEntry) => entry.name);
    const count = pending.names.length;
    AlertDialog.show({
      title: $r('app.string.files_delete'),
      message: count > 0
        ? $r('app.string.files_delete_dir_confirm', count)
        : $r('app.string.files_delete_dir_empty'),
      primaryButton: {
        value: $r('app.string.common_cancel'),
        action: () => {
          this.cancelDirDelete();
        }
      },
      secondaryButton: {
        value: $r('app.string.common_confirm'),
        action: () => {
          this.beginDirDelete();
        }
      },
      cancel: () => {
        this.cancelDirDelete();
      }
    });
  }

  /** Delete what the scan found, then remove the now-empty directory itself. */
  private beginDirDelete(): void {
    const pending = this.pendingDirDelete;
    if (pending === null || this.sessionId.length === 0) {
      return;
    }
    const windows = this.separatorOf(pending.path) === '\\';
    for (let i = 0; i < pending.names.length; i++) {
      removeFile(this.sessionId, pending.id,
        joinPath(pending.path, pending.names[i], windows), i, pending.isRemote);
    }
    if (pending.names.length === 0) {
      this.settleDirDelete();
    } else {
      this.setStatusAfterAction($r('app.string.files_status_deleting'));
    }
  }

  /** All scanned entries have answered: finish, or report the first error and leave the directory. */
  private settleDirDelete(): void {
    const pending = this.pendingDirDelete;
    if (pending === null || pending.done < pending.names.length) {
      return;
    }
    this.pendingDirDelete = null;
    this.busy = false;
    this.progress = null;
    if (pending.failed) {
      this.fail(pending.error.length > 0
        ? (pending.error as ResourceStr)
        : $r('app.string.files_error_delete'));
      return;
    }
    this.finishDirDelete(pending);
  }

  /** All scanned files are gone: remove the empty directory and refresh the listing we came from. */
  private finishDirDelete(pending: PendingDirDelete): void {
    this.selected = [];
    // RemoveDir can answer under this same id; it is not a transfer completion.
    this.ignoredJobIds.add(pending.id);
    removeDir(this.sessionId, pending.id, pending.path, pending.isRemote);
    this.setStatusAfterAction($r('app.string.files_delete_done'));
    this.reload();
  }

  /** Dismissed the scanned-count dialog: drop the core's pending remove job too. */
  private cancelDirDelete(): void {
    const pending = this.pendingDirDelete;
    if (pending === null) {
      return;
    }
    this.pendingDirDelete = null;
    this.busy = false;
    if (this.sessionId.length > 0) {
      this.ignoredJobIds.add(pending.id);
      cancelJob(this.sessionId, pending.id);
    }
    this.setStatusAfterAction($r('app.string.files_delete_cancelled'));
  }

  /** Carry out whatever the name sheet was opened for. */
  private applyName(): void {
    const name = this.nameInput.trim();
    if (name.length === 0) {
      return;
    }
    const isRemote = this.side === SIDE_REMOTE;
    // Rename and mkdir act on the pane on screen. On the local pane that is always the phone's
    // `/`, whatever peer the other pane is talking to.
    const windows = this.separatorOf(this.path) === '\\';
    if (this.renameTarget !== null) {
      renameFile(this.sessionId, nextTransferJobId(),
        joinPath(this.path, this.renameTarget.name, windows), name, isRemote);
      this.renameTarget = null;
    } else {
      createDir(this.sessionId, nextTransferJobId(), joinPath(this.path, name, windows), isRemote);
    }
    this.nameSheetOpen = false;
  }

  /** The sheet that takes a name, for a rename and for a new folder alike. */
  @Builder
  private buildNameSheet() {
    Column({ space: $r('app.float.space_md') }) {
      Text(this.nameSheetTitle)
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')
        .padding({ top: $r('app.float.sheet_top_inset') })

      TextInput({ text: this.nameInput, placeholder: $r('app.string.files_name_hint') })
        .width('100%')
        .height($r('app.float.touch_target_min'))
        .fontSize($r('app.float.font_body'))
        .borderRadius($r('app.float.radius_control'))
        .backgroundColor($r('app.color.input_bg'))
        .placeholderColor($r('app.color.input_placeholder'))
        .onChange((value: string) => {
          this.nameInput = value;
        })

      Button($r('app.string.common_confirm'))
        .width('100%')
        .height($r('app.float.touch_target_min'))
        .fontSize($r('app.float.font_body'))
        .backgroundColor($r('app.color.brand'))
        .fontColor($r('app.color.on_brand'))
        .borderRadius($r('app.float.radius_control'))
        .enabled(this.nameInput.trim().length > 0)
        .onClick(() => {
          this.applyName();
        })
    }
    .width('100%')
    .padding(16)
    .alignItems(HorizontalAlign.Start)
  }

  /** Where a transfer from the visible side lands. */
  private otherSidePath(): string {
    return this.side === SIDE_REMOTE ? this.localPath : this.remotePath;
  }

  build() {
    Column() {
      this.buildPathBar()
      this.buildSideSwitch()
      this.buildListing()
      this.buildActionBar()
    }
    .width('100%')
    .height('100%')
    // Held to a readable width on a tablet or a 2in1, as the shell does: a file list stretched
    // across a 12-inch screen puts the name at one edge and its size at the other.
    .constraintSize({
      maxWidth: maxContentWidth(this.breakpoint) > 0 ? maxContentWidth(this.breakpoint) : 100000
    })
    .backgroundColor($r('app.color.bg_page'))
    // The window is laid out full screen (EntryAbility), so the framework insets nothing and this
    // page has to keep its own path bar out from under the status bar. It had no inset at all: the
    // back arrow and the path sat in the first band of the screen, under the clock.
    //
    // The values are published by the ability from the window's avoid areas and republished on
    // every change, so a rotation or a fold is followed without anything here listening.
    .padding({
      top: this.safeTop(),
      bottom: this.safeBottom()
    })
    .bindSheet(this.nameSheetOpen, this.buildNameSheet(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: true,
      // A bottom sheet below 600vp, a floating panel above it: the platform picks by itself.
      preferType: SheetType.POPUP,
      showClose: true,
      onDisappear: () => {
        this.nameSheetOpen = false;
        this.renameTarget = null;
      }
    })
  }

  /** Room for the status bar, in vp. */
  private safeTop(): number {
    if (this.insets.statusBarPx <= 0) {
      return 0;
    }
    return this.getUIContext().px2vp(this.insets.statusBarPx);
  }

  /** Room for the gesture indicator, in vp. */
  private safeBottom(): number {
    if (this.insets.navIndicatorPx <= 0) {
      return 0;
    }
    return this.getUIContext().px2vp(this.insets.navIndicatorPx);
  }

  /**
   * Where the browser is, and what can be done there.
   *
   * The path stays a plain Text rather than moving into an action bar: it is the one thing on this
   * page that has to be readable at a glance, and it is as long as the peer's directories -- so it
   * takes the width it needs. The three commands are the platform's round buttons.
   */
  @Builder
  private buildPathBar() {
    // Two lines rather than one: the commands, then the path.
    //
    // Side by side, the action bar's three round buttons took about 640 of the 1232 usable pixels
    // and the path was left with 430 -- on the emulator "C:\Users\Administrator" rendered as
    // "C:...", so the one thing on this page that has to be readable at a glance was the thing
    // that was cut off. The bar keeps the buttons; the path gets the full width on its own line.
    Column({ space: $r('app.float.space_xs') }) {
      HdsActionBar({
        startButtons: [
          new ActionBarButton({
            baseIcon: $r('sys.symbol.arrow_up'),
            iconFillColor: ColorMetrics.resourceColor($r('app.color.text_title')),
            accessibilityText: $r('app.string.files_up'),
            enabled: this.path.length > 0,
            onClick: () => {
              this.goUp();
            }
          })
        ],
        endButtons: [
          new ActionBarButton({
            baseIcon: $r('sys.symbol.folder_badge_plus'),
            iconFillColor: ColorMetrics.resourceColor($r('app.color.text_title')),
            accessibilityText: $r('app.string.files_new_folder'),
            onClick: () => {
              this.renameTarget = null;
              this.nameInput = '';
              this.nameSheetTitle = $r('app.string.files_new_folder');
              this.nameSheetOpen = true;
            }
          }),
          new ActionBarButton({
            baseIcon: $r('sys.symbol.xmark'),
            iconFillColor: ColorMetrics.resourceColor($r('app.color.text_title')),
            accessibilityText: $r('app.string.files_close'),
            onClick: () => {
              this.onExit();
            }
          })
        ],
        actionBarStyle: new ActionBarStyle({
          backgroundColor: ColorMetrics.resourceColor(Color.Transparent)
        })
      })

      Text(this.path.length > 0 ? this.path : '/')
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
  }

  /**
   * Which end of the transfer is on screen.
   *
   * The platform's segmented control rather than two buttons that each redraw themselves as
   * selected. It brings the selected pill, the sliding indicator and the accessibility semantics
   * with it -- and it reports the choice as an index, which `sideIndexOf`/`sideAt` translate.
   */
  @Builder
  private buildSideSwitch() {
    CapsuleSegmentButtonV2({
      items: this.sideItems(),
      selectedIndex: this.sideIndexOf(),
      onItemClicked: (index: number) => {
        this.showSide(this.sideAt(index));
      },
      // The page's own colours: the segmented control's defaults are the system palette, and this
      // page is drawn in the app's.
      itemSelectedBackgroundColor: ColorMetrics.resourceColor($r('app.color.brand')),
      itemSelectedFontColor: ColorMetrics.resourceColor($r('app.color.on_brand')),
      itemFontColor: ColorMetrics.resourceColor($r('app.color.text_title')),
      buttonBackgroundColor: ColorMetrics.resourceColor($r('app.color.bg_card')),
      itemBorderRadius: LengthMetrics.vp(20),
      buttonBorderRadius: LengthMetrics.vp(22)
    })
      .width('100%')
      .padding({ left: 12, right: 12, bottom: 8 })
  }

  /** The two ends, in the order the control shows them. */
  private sideItems(): SegmentButtonV2Items {
    return new SegmentButtonV2Items([
      { text: $r('app.string.files_remote') },
      { text: $r('app.string.files_local') }
    ]);
  }

  /** Where the side on screen sits in that order. */
  private sideIndexOf(): number {
    return this.side === SIDE_LOCAL ? 1 : 0;
  }

  /** The side at an index of that order. */
  private sideAt(index: number): string {
    return index === 1 ? SIDE_LOCAL : SIDE_REMOTE;
  }

  @Builder
  private buildListing() {
    List({ space: 0 }) {
      ForEach(this.entries, (entry: FileEntry) => {
        ListItem() {
          Row({ space: $r('app.float.space_md') }) {
            // The system's own folder and document symbols. Emoji were here, which are drawn by a
            // font rather than by the platform and look nothing like the rest of the system.
            SymbolGlyph(isDirectory(entry) ? $r('sys.symbol.folder') : $r('sys.symbol.doc'))
              .fontSize($r('app.float.font_title'))
              .fontColor([isDirectory(entry)
                ? $r('app.color.brand_text') : $r('app.color.text_secondary')])
            Column({ space: $r('app.float.space_xxs') }) {
              Text(entry.name)
                .fontSize($r('app.float.font_body'))
                .fontColor($r('app.color.text_title'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              if (!isDirectory(entry)) {
                Text(formatSize(entry.size))
                  .fontSize($r('app.float.font_caption'))
                  .fontColor($r('app.color.text_secondary'))
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)

            if (this.selected.includes(entry.name)) {
              SymbolGlyph($r('sys.symbol.checkmark'))
                .fontSize($r('app.float.font_body'))
                .fontColor([$r('app.color.brand_text')])
            }

            // The row's own tap enters a directory or selects a file, so the menu gets its own
            // target at the end of the row. Bound to the whole ListItem it competed with the tap
            // for the same gesture -- a light touch sometimes opened the menu instead of entering
            // the folder, and a long press did nothing at all. Same arrangement as PeerCard.
            //
            // The box is a full touch target; the glyph alone would be about 28vp.
            SymbolGlyph($r('sys.symbol.dot_grid_1x2'))
              .fontSize($r('app.float.font_title'))
              .fontColor([$r('app.color.text_secondary')])
              .height($r('app.float.control_height'))
              .width($r('app.float.control_height'))
              .padding({ left: $r('app.float.space_sm'), right: $r('app.float.space_sm') })
              .bindMenu(this.entryMenu(entry))
              .accessibilityText($r('app.string.files_entry_actions'))
              .flexShrink(0)
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 10, bottom: 10 })
        }
        .onClick(() => {
          this.activate(entry);
        })
      }, (entry: FileEntry) => entry.name)

      if (this.entries.length === 0) {
        ListItem() {
          // The shared empty state, as on every other list. This was a single line of grey text:
          // no symbol, no card, and -- in a page whose whole purpose is moving files -- no word
          // about what to do next. While a directory is being read it says so instead, so a slow
          // read does not look like an empty folder.
          if (this.busy) {
            EmptyState({
              icon: $r('sys.symbol.clock'),
              title: $r('app.string.files_loading'),
              compact: true
            })
          } else {
            EmptyState({
              icon: $r('sys.symbol.folder'),
              title: $r('app.string.files_empty'),
              hint: $r('app.string.files_empty_hint'),
              compact: true
            })
          }
        }
      }
    }
    .width('100%')
    .layoutWeight(1)
    .scrollBar(BarState.Auto)
  }

  @Builder
  private buildActionBar() {
    // The platform's action bar for the two commands, with the counters and the status line above
    // it. The bar holds icon buttons only, so the words live on the line above -- which is also
    // where the numbers go, and that line was there already.
    //
    // The old version was a Row of two word-buttons beside the counters, all on one line: three
    // different weights of text competing for the same strip, and on a narrow phone the counters
    // were the first thing to be clipped.
    Column({ space: $r('app.float.space_tight') }) {
      Row({ space: $r('app.float.space_sm') }) {
        // A bare number here read as "3" with nothing to say what it counted. While a job is
        // reporting it shows the core's own per-file figures, which are the only numbers it sends;
        // otherwise it counts the selection.
        if (this.progress !== null) {
          Text(this.progress.text)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
        } else if (this.selected.length > 0) {
          Text($r('app.string.files_selected_count', this.selected.length))
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .layoutWeight(1)
        } else {
          // Nothing selected: hold the row's height so the bar beside it does not move when a
          // selection starts.
          Blank().layoutWeight(1)
        }

        HdsActionBar({
          startButtons: this.actionBarStartButtons(),
          primaryButton: new ActionBarButton({
            // The arrow says which way the files go, and it flips with the pane -- the words that
            // used to qualify it are gone with the button, so the arrow has to carry the meaning.
            baseIcon: this.side === SIDE_REMOTE
              ? $r('sys.symbol.arrow_down') : $r('sys.symbol.arrow_up'),
            iconFillColor: ColorMetrics.resourceColor($r('app.color.on_brand')),
            accessibilityText: this.side === SIDE_REMOTE
              ? $r('app.string.files_download') : $r('app.string.files_upload'),
            enabled: this.selected.length > 0 && !this.busy && !this.sessionEnded,
            onClick: () => {
              this.transfer();
            }
          }),
          actionBarStyle: new ActionBarStyle({
            backgroundColor: ColorMetrics.resourceColor(Color.Transparent)
          }),
          // Expanded, always.
          //
          // A bar with a primary button starts collapsed -- the primary alone, with the other
          // buttons hidden until it is tapped -- and that default is what this bar had. On the
          // device the bottom strip therefore showed one round button where there are two: the
          // pick-from-device control was not drawn, and the only way to send a file was missing.
          isExpand: true
        })
      }
      .width('100%')

      // Drawn whatever the status is. It used to require a string, and every status this page sets
      // is a $r(...) resource -- so the whole line, failures included, was never on screen.
      Text(this.status)
        .fontSize($r('app.float.font_caption'))
        .fontColor(this.statusIsError ? $r('app.color.danger') : $r('app.color.text_secondary'))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 14 })
    .backgroundColor($r('app.color.bg_card'))
  }

  /**
   * The action bar's left group.
   *
   * While jobs are running its one command is stop; otherwise it is the system picker. That keeps
   * the bar to two buttons on a phone and gives a transfer a way out that does not end the session.
   */
  private actionBarStartButtons(): ActionBarButton[] {
    const buttons: ActionBarButton[] = [];
    if (this.busy && this.pendingJobs.size > 0) {
      buttons.push(new ActionBarButton({
        baseIcon: $r('sys.symbol.xmark'),
        iconFillColor: ColorMetrics.resourceColor($r('app.color.danger')),
        accessibilityText: $r('app.string.files_cancel_transfer'),
        onClick: () => {
          this.cancelTransfers();
        }
      }));
    }
    buttons.push(new ActionBarButton({
      // The system picker. An icon, not the "从本机选择" label it carried: the bar is the
      // place for the command, and the folder mark on it is what the same control carries
      // in the file browser above.
      baseIcon: $r('sys.symbol.folder_badge_plus'),
      iconFillColor: ColorMetrics.resourceColor($r('app.color.brand_text')),
      accessibilityText: $r('app.string.files_pick_from_device'),
      // Nothing can be sent once the connection is gone; a control that looks live would
      // just fail again on tap. A transfer in flight also owns the bar until it stops.
      enabled: !this.busy && !this.sessionEnded,
      onClick: () => {
        this.pickAndSend();
      }
    }));
    return buttons;
  }
}
