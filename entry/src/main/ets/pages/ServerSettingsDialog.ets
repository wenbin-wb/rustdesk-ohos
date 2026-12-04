/*
 * RD远控 - HarmonyOS 远程桌面客户端
 * Copyright (C) 2026 wenbin
 * SPDX-License-Identifier: AGPL-3.0
 */
import { ConfigManager, ServerConfig } from '../platform/ConfigStorage';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { messageOf } from '../common/errors';

const DOMAIN = 0x0000;
const TAG = 'RustDeskServerCfg';

/** Which server field an input edits. */
enum ServerField {
  Id,
  Relay,
  Api,
  Key
}

/**
 * Self-hosted / relay server settings.
 *
 * Every colour comes from a resource token so the dialog follows dark mode. That matters
 * here more than elsewhere: a TextInput whose background is a fixed light grey while the
 * placeholder colour follows the system theme produces light text on a light field in dark
 * mode, which is unreadable. Both the background and the placeholder come from tokens now.
 *
 * The values are an @Link to the page's own state rather than something this dialog reads
 * for itself. When it read on aboutToAppear the fields came up empty on reopen: the dialog
 * instance is tied to its controller, which is a member of the page, so the read happened
 * once, before the core and preferences were ready, and never again. The page now loads the
 * configuration and then opens the dialog, so what is shown is always what was loaded.
 */
@CustomDialog
export struct ServerSettingsDialog {
  controller: CustomDialogController;
  /** Owned by the page; edited here and saved back through ConfigManager. */
  @Link serverCfg: ServerConfig;
  /** A resource rather than a string, so the line is shown in the user's language. */
  @State statusMsg: ResourceStr = '';
  /** Whether there is anything to show: a resource has no emptiness of its own. */
  @State hasStatus: boolean = false;
  /**
   * Whether a save is in flight.
   *
   * The write is a preferences flush behind an await. A second tap while it was in flight wrote the
   * configuration twice and called `onSaved` twice, which rebuilt the page under the dialog.
   */
  @State saving: boolean = false;
  /** Handed the configuration that was just written, so the page need not read it back. */
  onSaved?: (cfg: ServerConfig) => void;

  /**
   * Save and close.
   *
   * The failure path reports rather than closing silently. Closing regardless would tell the
   * user the settings were applied when they were not; staying open with no message, which is
   * what this used to do, looks like the button did nothing at all.
   */
  private async saveConfig(): Promise<void> {
    if (this.saving) {
      return;
    }
    this.saving = true;
    this.hasStatus = false;
    const cfg: ServerConfig = {
      idServer: this.serverCfg.idServer.trim(),
      relayServer: this.serverCfg.relayServer.trim(),
      apiServer: this.serverCfg.apiServer.trim(),
      key: this.serverCfg.key.trim(),
      webClientUrl: (this.serverCfg.webClientUrl || '').trim()
    };
    // Checked before the write, not after the first failed connection.
    //
    // These fields end up as hosts and URLs. A value with a space, a scheme written twice, or a
    // path where a host belongs is accepted by the store and then fails silently when the core
    // tries to use it -- the app simply never connects, with nothing pointing at the field that
    // caused it. An empty field means "built-in", which is why empty is allowed.
    const invalid = invalidServerField(cfg);
    if (invalid !== NO_PROBLEM) {
      this.statusMsg = invalid;
      this.hasStatus = true;
      this.saving = false;
      return;
    }
    try {
      await ConfigManager.getInstance().saveServerConfig(cfg);
      this.serverCfg = cfg;
      if (this.onSaved) {
        this.onSaved(cfg);
      }
      this.controller.close();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'could not save the server configuration: %{public}s', messageOf(e));
      this.statusMsg = $r('app.string.settings_save_failed');
      this.hasStatus = true;
    } finally {
      // Cleared on every path: a closed dialog keeps this object alive until the page rebuilds,
      // and a stuck flag would make the next open unable to save.
      this.saving = false;
    }
  }

  /**
   * One labelled input.
   *
   * The field name is passed, not the value, and the value is read from `serverCfg` inside the
   * builder. ArkUI does not refresh a @Builder whose parameters are passed by value, so a
   * builder taking the text would keep showing whatever it was first given -- the fields would
   * ignore both the page's load and Reset, leaving the dialog showing one configuration while
   * saving another. Reading the @Link state here keeps the two in step. The key is a literal
   * that never changes, so passing it by value is safe.
   */
  @Builder
  private field(field: ServerField, label: ResourceStr, placeholder: ResourceStr) {
    Column({ space: $r('app.float.space_xs') }) {
      Text(label)
        .fontSize($r('app.float.font_caption'))
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.text_secondary'))
        .width('100%')
      TextInput({ text: this.valueOfField(field), placeholder: placeholder })
        .height($r('app.float.field_height'))
        .fontSize($r('app.float.font_body'))
        .fontColor($r('app.color.input_text'))
        .placeholderColor($r('app.color.input_placeholder'))
        .backgroundColor($r('app.color.input_bg'))
        .borderRadius($r('app.float.radius_control'))
        .onChange((v: string) => {
          this.setField(field, v);
        })
    }
    .width('100%')
  }

  private valueOfField(field: ServerField): string {
    switch (field) {
      case ServerField.Id: return this.serverCfg.idServer;
      case ServerField.Relay: return this.serverCfg.relayServer;
      case ServerField.Api: return this.serverCfg.apiServer;
      default: return this.serverCfg.key;
    }
  }

  /**
   * Whether the API address as typed would travel unencrypted.
   *
   * A bare host gets the http scheme when it is used (see AccountService), so it counts as
   * cleartext too. An empty field means the built-in server, which is https and does not warn.
   */
  private apiIsCleartext(): boolean {
    const api = this.serverCfg.apiServer.trim();
    if (api.length === 0) {
      return false;
    }
    return !api.startsWith('https://');
  }

  private setField(field: ServerField, value: string): void {
    switch (field) {
      case ServerField.Id: this.serverCfg.idServer = value; break;
      case ServerField.Relay: this.serverCfg.relayServer = value; break;
      case ServerField.Api: this.serverCfg.apiServer = value; break;
      default: this.serverCfg.key = value; break;
    }
  }

  build() {
    Column({ space: $r('app.float.space_lg') }) {
      Row() {
        Text($r('app.string.dialog_server_title'))
          .fontSize($r('app.float.font_subtitle'))
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.text_title'))
        Blank()
        Button($r('app.string.common_close'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.text_secondary'))
          .backgroundColor(Color.Transparent)
          .onClick(() => {
            this.controller.close();
          })
      }
      .width('100%')

      Text($r('app.string.dialog_server_hint'))
        .fontSize($r('app.float.font_caption'))
        .fontColor($r('app.color.text_hint'))
        .width('100%')

      Column({ space: $r('app.float.space_md') }) {
        this.field(ServerField.Id, $r('app.string.dialog_server_id'), 'custom.rustdesk.com')
        this.field(ServerField.Relay, $r('app.string.dialog_server_relay'), 'relay.example.com')
        this.field(ServerField.Api, $r('app.string.dialog_server_api'), 'http://custom.rustdesk.com:21114')
        this.field(ServerField.Key, $r('app.string.dialog_server_key'), 'Base64')
      }
      .width('100%')

      // Said only when it is true, and said rather than changed.
      //
      // A self-hosted server usually speaks plain HTTP -- the core's own `get_api_server` builds
      // `http://host:21114` -- and rewriting the scheme to https would quietly cut off every
      // deployment that does not have TLS. But signing in over it sends the password in clear, and
      // that is worth a line on the screen where the address is entered.
      if (this.apiIsCleartext()) {
        Text($r('app.string.dialog_server_cleartext_warning'))
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.warning'))
          .width('100%')
      }

      if (this.hasStatus) {
        Text(this.statusMsg)
          .fontSize($r('app.float.font_caption'))
          .fontColor($r('app.color.danger'))
          .width('100%')
      }

      Row({ space: $r('app.float.space_md') }) {
        Button($r('app.string.dialog_server_reset'))
          .layoutWeight(1)
          .height($r('app.float.control_height'))
          .fontSize($r('app.float.font_body'))
          .backgroundColor($r('app.color.bg_subtle'))
          .fontColor($r('app.color.text_body'))
          .borderRadius($r('app.float.radius_control'))
          .onClick(() => {
            // Clearing the fields restores the core's built-in default, which is the public
            // servers; save is still what applies it.
            this.serverCfg = {
              idServer: '',
              relayServer: '',
              apiServer: '',
              key: '',
              webClientUrl: ''
            };
          })

        Button($r('app.string.dialog_server_save'))
          .layoutWeight(1)
          .height($r('app.float.control_height'))
          .fontSize($r('app.float.font_body'))
          .fontWeight(FontWeight.Medium)
          .backgroundColor($r('app.color.brand'))
          .fontColor($r('app.color.on_brand'))
          .borderRadius($r('app.float.radius_control'))
          // A second tap while the write is in flight saved twice and called onSaved twice.
          .enabled(!this.saving)
          .onClick(() => {
            this.saveConfig();
          })
      }
      .width('100%')
      .margin({ top: 8 })
    }
    .width('92%')
    .padding($r('app.float.space_lg'))
    .backgroundColor($r('app.color.dialog_bg'))
    .borderRadius($r('app.float.radius_card'))
  }
}

/**
 * What is wrong with a server configuration, or empty when nothing is.
 *
 * A host is a host: no scheme, no path, no whitespace. The API address is the one that takes a URL,
 * and it may be written with or without a scheme -- the connection path adds `http://` when it is
 * missing -- so it is only checked for the characters that cannot appear in one.
 *
 * Empty means the built-in server, on every field, so empty is always valid.
 */
/**
 * The 'nothing is wrong' answer.
 *
 * The validator answers with a message, and there is no empty one -- so the absence of a problem
 * needs a value of its own. Identity comparison against this is what the caller does.
 */
const NO_PROBLEM: Resource = $r('app.string.app_name');

function invalidServerField(cfg: ServerConfig): Resource {
  const hosts: string[] = [cfg.idServer, cfg.relayServer];
  for (const host of hosts) {
    if (host.length > 0 && !isHost(host)) {
      return $r('app.string.dialog_server_bad_host');
    }
  }
  if (cfg.apiServer.length > 0 && !isApiAddress(cfg.apiServer)) {
    return $r('app.string.dialog_server_bad_api');
  }
  if (cfg.key.length > 0 && /\s/.test(cfg.key)) {
    return $r('app.string.dialog_server_bad_key');
  }
  return NO_PROBLEM;
}

/** `host`, `host:port` or `[v6]:port` -- the forms a rendezvous or relay address takes. */

/** `host`, `host:port` or `[v6]:port` -- the forms a rendezvous or relay address takes. */
function isHost(value: string): boolean {
  if (/\s/.test(value)) {
    return false;
  }
  let rest = value;
  if (rest.startsWith('[')) {
    // A bracketed IPv6 literal, optionally with a port.
    const close = rest.indexOf(']');
    if (close < 0) {
      return false;
    }
    rest = rest.substring(close + 1);
    return rest.length === 0 || /^:\d+$/.test(rest);
  }
  const colon = rest.lastIndexOf(':');
  if (colon >= 0) {
    const port = rest.substring(colon + 1);
    if (!/^\d+$/.test(port)) {
      return false;
    }
    rest = rest.substring(0, colon);
  }
  // No scheme and no path: a host is a name, not a URL.
  return rest.length > 0 && !/[/\\]/.test(rest);
}

/** A host or an http(s) URL, with nothing in it that a URL cannot contain. */
function isApiAddress(value: string): boolean {
  if (/\s/.test(value)) {
    return false;
  }
  let rest = value;
  if (rest.startsWith('https://')) {
    rest = rest.substring('https://'.length);
  } else if (rest.startsWith('http://')) {
    rest = rest.substring('http://'.length);
  }
  // Anything left that names a scheme again means the field was written twice.
  if (rest.indexOf('://') >= 0) {
    return false;
  }
  return isHost(rest.split('/')[0]) && rest.length > 0;
}

