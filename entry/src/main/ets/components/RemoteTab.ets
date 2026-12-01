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

import { SectionCard } from './SectionCard';
import { PeerCard } from './PeerCard';
import { ChipGroup, ChipGroupItemOptions } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { getMyId, getTemporaryPassword, updateTemporaryPassword, LanPeer, getLanPeerList } from '../platform/RustDeskBridge';
import { ConfigManager, StoredPeer } from '../platform/ConfigStorage';
import { loadStoredPeers, StoredPeerInfo } from '../platform/RustDeskBridge';

const DOMAIN = 0x0000;
const TAG = 'RustDeskRemote';

/** Group digits in threes, the way the ID is written in the desktop clients. */
export function formatId(input: string): string {
  const raw = input.replace(/\s+/g, '');
  const chunks: string[] = [];
  for (let i = 0; i < raw.length; i += 3) {
    chunks.push(raw.substring(i, Math.min(i + 3, raw.length)));
  }
  return chunks.join(' ');
}

@Component
export struct RemoteTab {
  /** Called when the user asks to connect to `targetId`. */
  onConnect: (targetId: string) => void = () => {};
  /** Called to open the server settings dialog. */
  onOpenServerSettings: () => void = () => {};

  @State private remoteIdInput: string = '';
  @State private myId: string = '';
  @State private oneTimePassword: string = '';
  @State private connectionStatus: ResourceStr = $r('app.string.status_ready');
  @State private subTab: number = 0;
  @State private recentDevices: StoredPeer[] = [];

  /** Whether the device-ID code is on screen. */
  @State private qrOpen: boolean = false;

  /**
   * Peers the core has heard from on the local network.
   *
   * Refreshed on a timer while the LAN sub-tab is showing, because discovery is continuous in the
   * core: a peer that announces itself a second after the tab opens should appear without the
   * user having to leave and come back.
   */
  @State private lanPeers: LanPeer[] = [];
  private lanTimerId: number = -1;

  /**
   * Incremented by the page whenever the stored peer list changes.
   *
   * This tab loads once, in aboutToAppear, and a TabContent stays alive after it has been
   * shown, so without this the recent list would keep showing its first-build contents.
   */
  @Prop @Watch('onPeersChanged') peersRevision: number = 0;

  aboutToAppear(): void {
    this.loadDeviceIdentity();
    this.loadPeers();
    this.lanTimerId = setInterval(() => {
      // Only read while the list is on screen: the core keeps discovering either way, and
      // re-reading a list nobody is looking at is wasted work.
      if (this.subTab === 1) {
        this.loadLanPeers();
      }
    }, 2000);
  }

  aboutToDisappear(): void {
    if (this.lanTimerId !== -1) {
      clearInterval(this.lanTimerId);
      this.lanTimerId = -1;
    }
  }

  private loadLanPeers(): void {
    try {
      this.lanPeers = getLanPeerList();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'could not read LAN peers: %{public}s', JSON.stringify(e));
    }
  }

  onPeersChanged(): void {
    this.loadPeers();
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
      this.oneTimePassword = getTemporaryPassword();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'device identity unavailable: %{public}s', JSON.stringify(e));
      this.myId = '';
      this.oneTimePassword = '';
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
      hilog.warn(DOMAIN, TAG, 'could not read a resource label: %{public}s', JSON.stringify(e));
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
  private loadPeers(): void {
    // Guarded like DevicesTab's identical call: this runs from aboutToAppear, and an
    // unhandled rejection on a startup path takes the process down.
    ConfigManager.getInstance().getRecentPeers().then((peers: StoredPeer[]) => {
      this.recentDevices = this.withCoreDetails(peers);
    }).catch((e: Object) => {
      hilog.warn(DOMAIN, TAG, 'could not load recent peers: %{public}s', JSON.stringify(e));
    });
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
    return peers.map((p: StoredPeer): StoredPeer => {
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
  private submit(): void {
    const raw = this.remoteIdInput.replace(/\s+/g, '');
    if (raw.length === 0) {
      this.connectionStatus = $r('app.string.error_invalid_id');
      return;
    }
    if (raw === this.myId.replace(/\s+/g, '')) {
      this.connectionStatus = $r('app.string.error_self_id');
      return;
    }
    this.connectionStatus = $r('app.string.session_request_sent');
    this.onConnect(this.remoteIdInput);
  }

  build() {
    Column({ space: 12 }) {
      this.buildConnectCard()
      this.buildThisDeviceCard()
      this.buildPeersCard()
    }
    .width('100%')
  }

  @Builder
  private buildConnectCard() {
    SectionCard({
      title: $r('app.string.home_connect_title')
      // No trailing server here: the title bar carries it as the page's subtitle, on every page.
      // Showing it twice a centimetre apart is how a screen starts to look busy without saying more.
    }) {
      Column({ space: 12 }) {
        // The raw digits are kept in state and formatting is applied only for display of the
        // local id and at submission. Reformatting on every keystroke -- which is what putting
        // formatId() in onChange did -- rewrites the field the user is typing into, moves the
        // caret to the end, and can disagree with the numeric input filter about the contents.
        // A dropped or transposed digit here means connecting to a different machine.
        TextInput({ placeholder: $r('app.string.home_id_placeholder'), text: this.remoteIdInput })
          .type(InputType.Number)
          .height(48)
          .fontSize($r('app.float.font_subtitle'))
          .borderRadius($r('app.float.radius_control'))
          .backgroundColor($r('app.color.bg_subtle'))
          .placeholderColor($r('app.color.text_hint'))
          .accessibilityText($r('app.string.home_id_placeholder'))
          .onChange((value: string) => {
            this.remoteIdInput = value.replace(/\s+/g, '');
          })
          .onSubmit(() => {
            this.submit();
          })

        // One action. A "传输文件" button sat beside this one and did nothing when tapped: its
        // handler was an empty function, because no file-transfer UI was ever built behind it.
        //
        // The bridge itself is not the obstacle -- it already exposes the whole API
        // (sessionAddFileTransfer, sessionSendFiles, sessionReadRemoteDir/Sync, sessionCreateDir,
        // sessionRemoveFile, sessionRenameFile), and nothing calls any of it. What is missing is the
        // screens. A button that appears to work and silently does not is worse than one that is
        // not there, so it comes back with the feature rather than before it.
        Button($r('app.string.home_connect'))
          .width('100%')
          .height(44)
          .fontSize($r('app.float.font_subtitle'))
          .fontWeight(FontWeight.Medium)
          .backgroundColor($r('app.color.brand'))
          .fontColor($r('app.color.on_brand'))
          .borderRadius($r('app.float.radius_control'))
          .enabled(this.remoteIdInput.length > 0)
          .onClick(() => {
            this.submit();
          })

        Row() {
          Text(this.connectionStatus)
            .fontSize($r('app.float.font_caption'))
            .fontColor($r('app.color.text_secondary'))
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .width('100%')
        .accessibilityGroup(true)
        .padding({ left: 12, right: 12, top: 8, bottom: 8 })
        .backgroundColor($r('app.color.bg_subtle'))
        .borderRadius($r('app.float.radius_control'))
      }
      .width('100%')
    }
  }

  @Builder
  private buildThisDeviceCard() {
    SectionCard({
      title: $r('app.string.home_my_device_title'),
      trailing: $r('app.string.status_service_running'),
      statusColor: $r('app.color.status_online')
    }) {
      Column({ space: 12 }) {
        Divider()
          .color($r('app.color.divider'))
          .accessibilityLevel('no')

        Row() {
          Column({ space: 4 }) {
            Text($r('app.string.home_my_id'))
              .fontSize($r('app.float.font_caption'))
              .fontColor($r('app.color.text_secondary'))
            Text(this.myId.length > 0 ? formatId(this.myId) : $r('app.string.home_id_generating'))
              .fontSize($r('app.float.font_display'))
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.text_title'))
          }
          .alignItems(HorizontalAlign.Start)
          // One announcement for the pair, rather than the label and the value read apart.
          .accessibilityGroup(true)

          Blank()

          Column({ space: 4 }) {
            Row({ space: 6 }) {
              Text($r('app.string.home_one_time_password'))
                .fontSize($r('app.float.font_caption'))
                .fontColor($r('app.color.text_secondary'))
              // Rotating is a core operation; without this the password could only be read.
              // 40vp tall, the minimum touch target: this was 22, which is under half of it and
              // sits beside the password a user is trying to read.
              Button($r('app.string.home_refresh'))
                .fontSize($r('app.float.font_caption'))
                .height(40)
                .padding({ left: 12, right: 12 })
                .backgroundColor($r('app.color.bg_subtle'))
                .fontColor($r('app.color.brand'))
                .borderRadius($r('app.float.radius_pill'))
                .accessibilityText($r('app.string.a11y_refresh_password'))
                .onClick(() => {
                  this.rotateOneTimePassword();
                })
            }
            .alignItems(VerticalAlign.Center)

            Text(this.oneTimePassword.length > 0 ? this.oneTimePassword : '------')
              .fontSize($r('app.float.font_body_large'))
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.brand'))
          }
          .alignItems(HorizontalAlign.End)
          .accessibilityGroup(true)
        }
        .width('100%')

        // Handing the ID to the other device is what has to happen before anything can connect,
        // so it sits in this card rather than behind a menu.
        Button($r('app.string.session_qr_action'))
          .width('100%')
          .height(40)
          .fontSize($r('app.float.font_body'))
          .backgroundColor($r('app.color.bg_subtle'))
          .fontColor($r('app.color.brand'))
          .borderRadius($r('app.float.radius_control'))
          .enabled(this.myId.length > 0)
          .accessibilityText($r('app.string.a11y_share_id'))
          .onClick(() => {
            this.qrOpen = true;
          })
      }
      .width('100%')
      .bindSheet(this.qrOpen, this.buildIdCodeSheet(), {
        height: SheetSize.MEDIUM,
        dragBar: false,
        showClose: true,
        onDisappear: () => {
          this.qrOpen = false;
        }
      })
    }
  }

  /**
   * This device's ID as a code another device can read.
   *
   * The payload is the bare digits: that is what a peer types by hand, and the grouping is this
   * app's display convention, which the scanning side should not have to know about. Black on white
   * is fixed rather than themed, because a code's polarity is part of the format -- an inverted one
   * is not reliably readable.
   */
  @Builder
  private buildIdCodeSheet() {
    Column({ space: 16 }) {
      Text($r('app.string.session_qr_title'))
        .fontSize($r('app.float.font_title'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))
        .width('100%')

      QRCode(this.myId.replace(/\s+/g, ''))
        .width(220)
        .height(220)
        .color(Color.Black)
        .backgroundColor(Color.White)

      Text(formatId(this.myId))
        .fontSize($r('app.float.font_body_large'))
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.text_title'))

      Text($r('app.string.session_qr_hint'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_secondary'))
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Center)
    .padding({
      left: 24, right: 24,
      top: $r('app.float.sheet_top_inset'), bottom: 24
    })
  }

  /** Ask the core for a new one-time password and show it. */
  private rotateOneTimePassword(): void {
    try {
      updateTemporaryPassword();
      this.oneTimePassword = getTemporaryPassword();
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'could not rotate the one-time password: %{public}s', JSON.stringify(e));
    }
  }

  /**
   * The two device lists, under their choices.
   *
   * Not wrapped in a card. Each row is a card of its own, and a card inside a card is the shape the
   * app has been removing everywhere else: it reads as two surfaces where there is one, and it put
   * a white border around white cards. The address book has always drawn its cards straight onto
   * the page, and these lists are the same thing.
   */
  @Builder
  private buildPeersCard() {
    Column({ space: 12 }) {
      // Two choices that filter one list, which is what ChipGroup is for. It replaced a pair of
      // Text nodes with hand-set weight and colour, so the selection is now drawn by the
      // component that owns the style -- including its pressed and focus states.
      ChipGroup({
        items: this.peerSubTabs(),
        selectedIndexes: [this.subTab],
        onChange: (indexes: Array<number>) => {
          if (indexes.length > 0) {
            this.selectSubTab(indexes[0]);
          }
        }
      })
        .width('100%')

      if (this.subTab === 0) {
        if (this.recentDevices.length === 0) {
          this.buildEmptyState($r('app.string.peers_recent_empty'), $r('app.string.peers_recent_empty_hint'))
        } else {
          ForEach(this.recentDevices, (device: StoredPeer) => {
            this.buildPeerRow(device)
          }, (device: StoredPeer) => device.id)
        }
      } else {
        // The LAN list belongs to the core, which discovers peers continuously; this only
        // re-reads what it has found, so an empty list means nothing has been heard yet rather
        // than that a scan is pending.
        if (this.lanPeers.length === 0) {
          this.buildEmptyState($r('app.string.peers_lan_scanning'), $r('app.string.peers_lan_hint'))
        } else {
          ForEach(this.lanPeers, (peer: LanPeer) => {
            this.buildLanPeerRow(peer)
          }, (peer: LanPeer) => peer.id)
        }
      }
    }
    .width('100%')
  }

  /**
   * A device connected to before.
   *
   * The same card the address book uses, because this is the same thing: a device, with the
   * platform it runs, its name, its id and whether it can be reached. It was a plain two-line list
   * card, so the same machine looked like two different objects depending on which tab it was seen
   * from.
   *
   * Presence is not shown: this list comes from what this device has connected to, and nothing in
   * it says whether the peer is up. The address book gets that from the account's server.
   */
  @Builder
  private buildPeerRow(device: StoredPeer) {
    PeerCard({
      title: device.alias.length > 0 ? device.alias : device.id,
      subtitle: device.hostname.length > 0 && device.hostname !== device.alias
        ? `${device.hostname} · ${device.id}`
        : device.id,
      platform: device.platform,
      showPresence: false,
      onConnect: () => {
        this.remoteIdInput = device.id;
        this.onConnect(device.id);
      }
    })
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
      subtitle: `${peer.id} · ${peer.platform}`,
      platform: peer.platform,
      online: true,
      onConnect: () => {
        this.remoteIdInput = peer.id;
        this.onConnect(peer.id);
      }
    })
  }

  @Builder
  private buildEmptyState(primary: ResourceStr, hint: ResourceStr) {
    Column({ space: 6 }) {
      // One announcement for both lines: the hint belongs to the headline rather than standing on
      // its own in the reading order.
      Text(primary)
        .fontSize($r('app.float.font_body_small'))
        .fontColor($r('app.color.text_secondary'))
      Text(hint)
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_hint'))
        .textAlign(TextAlign.Center)
    }
    .width('100%')
    .padding({ top: 24, bottom: 24 })
    .alignItems(HorizontalAlign.Center)
    .accessibilityGroup(true)
  }
}
