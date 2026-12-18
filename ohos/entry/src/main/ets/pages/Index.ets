import { AppSnapshot } from '../data/Models';
import {
  ALL_PRIVACY_CATEGORIES,
  BindingAddress,
  parseServerConfig,
  PLACEHOLDER_FORMATS,
  PrivacyConfig,
  ServerConfig,
} from '../data/ServerConfig';
import { getAppController } from '../app/AppController';
import { OAuthClientView, PendingApprovalView } from '../server/OAuthService';
import { PairedDeviceView, PairingCodeView } from '../server/PairingService';
import { tunnelService, TunnelStatusView } from '../services/TunnelService';

@Entry
@Component
struct Index {
  @State running: boolean = false;
  @State status: string = 'Loading';
  @State host: string = '0.0.0.0';
  @State port: number = 8080;
  @State logs: Array<string> = [];
  @State config: ServerConfig = parseServerConfig('');
  @State pending: Array<PendingApprovalView> = [];
  @State clients: Array<OAuthClientView> = [];
  @State toolNames: Array<string> = [];
  @State pairingCode: string = '';
  @State pairingExpiresAt: number = 0;
  @State pairedDevices: Array<PairedDeviceView> = [];
  @State tunnelState: string = 'disconnected';
  @State tunnelUrl: string = '';
  @State tunnelMessage: string = '';
  @State activeTab: string = 'server';
  private timerId: number = -1;
  @State privacyCategories: Array<string> = ALL_PRIVACY_CATEGORIES.slice();
  private readonly listener: () => void = () => {
    this.refresh();
  };

  aboutToAppear(): void {
    getAppController().subscribe(this.listener);
    this.toolNames = getAppController().toolNames();
    this.refresh();
    this.timerId = setInterval(() => {
      this.refresh();
    }, 1000);
  }

  aboutToDisappear(): void {
    getAppController().unsubscribe(this.listener);
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
  }

  private refresh(): void {
    const snapshot: AppSnapshot = getAppController().snapshot();
    this.running = snapshot.running;
    this.status = snapshot.status;
    this.host = snapshot.host;
    this.port = snapshot.port;
    this.logs = snapshot.logs.slice();
    this.config = parseServerConfig(JSON.stringify(snapshot.config));
    this.privacyCategories = this.config.privacy.categories.slice();
    this.pending = getAppController().pendingApprovals();
    this.clients = getAppController().oauthClients();
    const pairing: PairingCodeView | undefined = getAppController().pairingCode();
    this.pairingCode = pairing !== undefined ? pairing.code : '';
    this.pairingExpiresAt = pairing !== undefined ? pairing.expiresAtMs : 0;
    this.pairedDevices = getAppController().pairedDevices();
    const tunnel: TunnelStatusView = getAppController().tunnelStatus();
    this.tunnelState = tunnel.state;
    this.tunnelUrl = tunnel.endpoints.length > 0 ? tunnel.endpoints[0].url : '';
    this.tunnelMessage = tunnel.message;
  }

  private editConfig(mutator: (config: ServerConfig) => void): void {
    const next = parseServerConfig(JSON.stringify(this.config));
    mutator(next);
    this.config = next;
  }

  private editPrivacy(mutator: (privacy: PrivacyConfig) => void): void {
    const next = parseServerConfig(JSON.stringify(this.config));
    mutator(next.privacy);
    this.config = next;
    this.privacyCategories = next.privacy.categories.slice();
  }

  private async saveSettings(): Promise<void> {
    await getAppController().updateConfig(parseServerConfig(JSON.stringify(this.config)));
    this.refresh();
  }

  private toggleDisabledTool(tool: string, disabled: boolean): void {
    const next = parseServerConfig(JSON.stringify(this.config));
    const set: Array<string> = next.disabledTools.filter((item: string) => item !== tool);
    if (disabled) {
      set.push(tool);
    }
    next.disabledTools = set;
    this.config = next;
  }

  private togglePrivacyCategory(category: string, enabled: boolean): void {
    const next = parseServerConfig(JSON.stringify(this.config));
    const set: Array<string> = next.privacy.categories.filter((item: string) => item !== category);
    if (enabled) {
      set.push(category);
    }
    next.privacy.categories = set;
    this.config = next;
    this.privacyCategories = set.slice();
  }

  @Builder
  tabButton(label: string, tab: string) {
    Button(label)
      .type(ButtonType.Normal)
      .backgroundColor(this.activeTab === tab ? '#2f6fed' : '#444444')
      .fontColor(Color.White)
      .margin(4)
      .onClick(() => {
        this.activeTab = tab;
      })
  }

  @Builder
  labelValue(label: string, value: string) {
    Row({ space: 8 }) {
      Text(label).fontSize(14).fontColor('#888888').width(210)
      Text(value).fontSize(14).layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 4, bottom: 4 })
  }

  @Builder
  toggleRow(label: string, value: boolean, onChange: (checked: boolean) => void) {
    Row({ space: 8 }) {
      Text(label).fontSize(14).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: value })
        .onChange((checked: boolean) => {
          onChange(checked);
        })
    }
    .width('100%')
    .padding({ top: 4, bottom: 4 })
  }

  @Builder
  sectionTitle(title: string) {
    Text(title)
      .fontSize(17)
      .fontWeight(FontWeight.Medium)
      .width('100%')
      .margin({ top: 12, bottom: 4 })
  }

  @Builder
  serverSection() {
    Column({ space: 6 }) {
      this.sectionTitle('Server')
      this.labelValue('Status', this.status)
      this.labelValue('Bind', `${this.host}:${this.config.port}`)
      this.labelValue('Protocol', this.config.httpsEnabled ? 'HTTPS' : 'HTTP')
      if (this.config.tunnelEnabled) {
        this.labelValue('Tunnel', this.tunnelState)
        if (this.tunnelUrl.length > 0) {
          Text(this.tunnelUrl)
            .fontSize(13)
            .width('100%')
            .copyOption(CopyOptions.LocalDevice)
            .padding(8)
            .backgroundColor('#2a2a2a')
            .borderRadius(6)
        }
        if (this.tunnelMessage.length > 0) {
          Text(this.tunnelMessage).fontSize(12).fontColor('#ffdf8a').width('100%')
        }
      }
      this.labelValue('Bearer token enabled', this.config.bearerTokenEnabled ? 'Yes' : 'No')
      this.labelValue('OAuth enabled', this.config.oauthEnabled ? 'Yes' : 'No')
      Row({ space: 10 }) {
        Button(this.running ? 'Stop Server' : 'Start Server')
          .onClick(() => {
            if (this.running) {
              getAppController().stop();
            } else {
              getAppController().start();
            }
          })
        Button('Restart')
          .onClick(() => {
            getAppController().restart();
          })
        Button('Refresh')
          .onClick(() => this.refresh())
      }
      Row({ space: 10 }) {
        Button('Grant Permissions')
          .onClick(() => {
            getAppController().requestPermissions();
          })
        Button('Accessibility Settings')
          .onClick(() => {
            getAppController().openAccessibilitySettings();
          })
      }
      this.sectionTitle('Bearer token')
      Text(this.config.bearerToken)
        .fontSize(12)
        .width('100%')
        .copyOption(CopyOptions.LocalDevice)
        .padding(8)
        .backgroundColor('#2a2a2a')
        .borderRadius(6)
      Button('Regenerate token')
        .onClick(() => {
          getAppController().regenerateToken();
        })
      Text(`Endpoints: GET /health, POST /mcp, OAuth metadata under /.well-known/`)
        .fontSize(12)
        .fontColor('#888888')
        .width('100%')
      if (this.running && (this.config.bearerTokenEnabled || this.config.oauthEnabled) && this.pairingCode.length > 0) {
        this.sectionTitle('Pair with a code')
        Text('Enter this code in the client to pair without copying a token.')
          .fontSize(12)
          .fontColor('#888888')
          .width('100%')
        Text(this.pairingCode)
          .fontSize(30)
          .fontWeight(FontWeight.Bold)
          .letterSpacing(9)
          .width('100%')
          .copyOption(CopyOptions.LocalDevice)
        Text(`Expires ${new Date(this.pairingExpiresAt).toTimeString().substring(0, 8)}`)
          .fontSize(12)
          .fontColor('#888888')
          .width('100%')
        Button('New code')
          .onClick(() => {
            getAppController().issuePairingCode();
            this.refresh();
          })
      }
      if (this.pending.length > 0) {
        this.sectionTitle('Pending OAuth approvals')
        ForEach(this.pending, (item: PendingApprovalView) => {
          Column({ space: 4 }) {
            Text(`${item.clientName} (${item.redirectHost})`)
              .fontSize(15)
              .fontWeight(FontWeight.Medium)
              .width('100%')
            Text(`Code: ${item.code}`)
              .fontSize(22)
              .fontWeight(FontWeight.Bold)
              .fontColor('#8ab4f8')
              .width('100%')
            if (item.isLoopback) {
              Text('Loopback redirect: access goes to an app on the computer where the login page is open.')
                .fontSize(12)
                .fontColor('#ffdf8a')
                .width('100%')
            }
            Row({ space: 10 }) {
              Button('Approve')
                .onClick(() => {
                  getAppController().approvePending(item.id);
                })
              Button('Deny')
                .onClick(() => {
                  getAppController().denyPending(item.id);
                })
            }
          }
          .width('100%')
          .padding(10)
          .backgroundColor('#2a2a2a')
          .borderRadius(8)
          .margin({ top: 4, bottom: 4 })
        }, (item: PendingApprovalView) => item.id)
      }
      this.sectionTitle('Connected OAuth clients')
      if (this.clients.length === 0) {
        Text('No OAuth clients yet.').fontSize(13).fontColor('#888888').width('100%')
      }
      ForEach(this.clients, (client: OAuthClientView) => {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text(client.clientName).fontSize(14).fontWeight(FontWeight.Medium)
            Text(`${client.redirectHost}${client.isCimd ? ' (metadata document)' : ''} · ${client.connections} connection(s)`)
              .fontSize(12)
              .fontColor('#888888')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Button('Revoke')
            .onClick(() => {
              getAppController().revokeClient(client.clientId);
            })
        }
        .width('100%')
        .padding({ top: 4, bottom: 4 })
      }, (client: OAuthClientView) => client.clientId)
      this.sectionTitle('Paired devices')
      if (this.pairedDevices.length === 0) {
        Text('No paired devices. A client appears here after it spends a pairing code.')
          .fontSize(13)
          .fontColor('#888888')
          .width('100%')
      } else {
        Button('Revoke all paired devices')
          .onClick(() => {
            getAppController().revokeAllPairedDevices();
            this.refresh();
          })
      }
      ForEach(this.pairedDevices, (device: PairedDeviceView) => {
        Row({ space: 8 }) {
          Column({ space: 2 }) {
            Text(device.name !== null ? device.name : device.id).fontSize(14).fontWeight(FontWeight.Medium)
            Text(`Paired ${new Date(device.createdAtMs).toLocaleString()} · Last used ${new Date(device.lastUsedAtMs).toLocaleString()}`)
              .fontSize(11)
              .fontColor('#888888')
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
          Button('Revoke')
            .onClick(() => {
              getAppController().revokePairedDevice(device.id);
              this.refresh();
            })
        }
        .width('100%')
        .padding({ top: 4, bottom: 4 })
      }, (device: PairedDeviceView) => device.id)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  settingsSection() {
    Column({ space: 6 }) {
      this.sectionTitle('Server settings')
      Text('Port').fontSize(13).fontColor('#888888').width('100%')
      TextInput({ text: `${this.config.port}`, placeholder: 'Port' })
        .type(InputType.Number)
        .onChange((value: string) => {
          const parsed = Number.parseInt(value, 10);
          if (Number.isFinite(parsed) && parsed >= 1 && parsed <= 65535) {
            this.editConfig((cfg: ServerConfig) => { cfg.port = parsed; });
          }
        })
      this.sectionTitle('Binding address')
      Row({ space: 8 }) {
        ForEach(['localhost', 'network', 'specific'], (address: string) => {
          Button(address)
            .type(ButtonType.Normal)
            .backgroundColor(this.config.bindingAddress === address ? '#2f6fed' : '#444444')
            .fontColor(Color.White)
            .onClick(() => {
              this.editConfig((cfg: ServerConfig) => {
                cfg.bindingAddress = address as BindingAddress;
              });
            })
        }, (address: string) => address)
      }
      if (this.config.bindingAddress === 'specific') {
        TextInput({ text: this.config.specificBindAddress, placeholder: 'Specific IP address' })
          .onChange((value: string) => {
            this.editConfig((cfg: ServerConfig) => { cfg.specificBindAddress = value.trim(); });
          })
      }
      Text('Bearer token').fontSize(13).fontColor('#888888').width('100%')
      TextInput({ text: this.config.bearerToken, placeholder: 'Bearer token' })
        .onChange((value: string) => {
          this.editConfig((cfg: ServerConfig) => { cfg.bearerToken = value.trim(); });
        })
      this.toggleRow('Bearer token authentication', this.config.bearerTokenEnabled, (checked: boolean) => {
        this.editConfig((cfg: ServerConfig) => { cfg.bearerTokenEnabled = checked; });
      })
      this.toggleRow('OAuth 2.1 authorization server', this.config.oauthEnabled, (checked: boolean) => {
        this.editConfig((cfg: ServerConfig) => { cfg.oauthEnabled = checked; });
      })
      Text('Device slug (tool prefix android_<slug>_)').fontSize(13).fontColor('#888888').width('100%')
      TextInput({ text: this.config.deviceSlug, placeholder: 'e.g. tablet' })
        .onChange((value: string) => {
          this.editConfig((cfg: ServerConfig) => { cfg.deviceSlug = value.trim(); });
        })
      Text('Public base URL override').fontSize(13).fontColor('#888888').width('100%')
      TextInput({ text: this.config.publicUrlOverride, placeholder: 'https://example.trycloudflare.com' })
        .onChange((value: string) => {
          this.editConfig((cfg: ServerConfig) => { cfg.publicUrlOverride = value.trim(); });
        })
      this.toggleRow('HTTPS', this.config.httpsEnabled, (checked: boolean) => {
        this.editConfig((cfg: ServerConfig) => { cfg.httpsEnabled = checked; });
      })
      if (this.config.httpsEnabled) {
        Row({ space: 8 }) {
          Button('Auto-generated').type(ButtonType.Normal)
            .backgroundColor(this.config.certificateSource === 'auto' ? '#2f6fed' : '#444444')
            .fontColor(Color.White)
            .onClick(() => {
              this.editConfig((cfg: ServerConfig) => { cfg.certificateSource = 'auto'; });
            })
          Button('Custom PEM').type(ButtonType.Normal)
            .backgroundColor(this.config.certificateSource === 'custom' ? '#2f6fed' : '#444444')
            .fontColor(Color.White)
            .onClick(() => {
              this.editConfig((cfg: ServerConfig) => { cfg.certificateSource = 'custom'; });
            })
        }
        if (this.config.certificateSource === 'auto') {
          TextInput({ text: this.config.certificateHostname, placeholder: 'Certificate hostname' })
            .onChange((value: string) => {
              this.editConfig((cfg: ServerConfig) => { cfg.certificateHostname = value.trim(); });
            })
        } else {
          TextArea({ text: this.config.certificatePem, placeholder: 'Certificate PEM' })
            .height(110)
            .onChange((value: string) => {
              this.editConfig((cfg: ServerConfig) => { cfg.certificatePem = value; });
            })
          TextArea({ text: this.config.privateKeyPem, placeholder: 'Private key PEM' })
            .height(110)
            .onChange((value: string) => {
              this.editConfig((cfg: ServerConfig) => { cfg.privateKeyPem = value; });
            })
        }
      }
      this.sectionTitle('Remote access tunnel')
      Text('Exposes the MCP server through a public HTTPS URL. Tunnelmole, Cloudflare (quick or token) and ngrok run through the built-in native tunnel module. Arc tunnel needs Android hardware attestation and is not available on HarmonyOS.')
        .fontSize(12)
        .fontColor('#888888')
        .width('100%')
      this.toggleRow('Tunnel enabled', this.config.tunnelEnabled, (checked: boolean) => {
        this.editConfig((cfg: ServerConfig) => { cfg.tunnelEnabled = checked; });
      })
      Row({ space: 8 }) {
        ForEach(['tunnelmole', 'arc', 'cloudflare', 'ngrok'], (provider: string) => {
          Button(provider)
            .type(ButtonType.Normal)
            .backgroundColor(this.config.tunnelProvider === provider ? '#2f6fed' : '#444444')
            .fontColor(Color.White)
            .onClick(() => {
              this.editConfig((cfg: ServerConfig) => { cfg.tunnelProvider = provider; });
            })
        }, (provider: string) => provider)
      }
      if (this.config.tunnelEnabled && this.config.tunnelProvider === 'arc') {
        Text('Ark tunnel requires Android hardware attestation and is not supported on HarmonyOS. Select tunnelmole, cloudflare or ngrok.')
          .fontSize(12)
          .fontColor('#ffdf8a')
          .width('100%')
      }
      if (this.config.tunnelEnabled) {
        if (this.config.tunnelProvider === 'ngrok') {
          TextInput({ text: this.config.ngrokAuthtoken, placeholder: 'ngrok authtoken' })
            .onChange((value: string) => {
              this.editConfig((cfg: ServerConfig) => { cfg.ngrokAuthtoken = value.trim(); });
            })
          TextInput({ text: this.config.ngrokDomain, placeholder: 'ngrok domain (optional)' })
            .onChange((value: string) => {
              this.editConfig((cfg: ServerConfig) => { cfg.ngrokDomain = value.trim(); });
            })
        } else if (this.config.tunnelProvider === 'cloudflare') {
          Row({ space: 8 }) {
            Button('quick').type(ButtonType.Normal)
              .backgroundColor(this.config.cloudflareTunnelMode !== 'token' ? '#2f6fed' : '#444444')
              .fontColor(Color.White)
              .onClick(() => {
                this.editConfig((cfg: ServerConfig) => { cfg.cloudflareTunnelMode = 'free'; });
              })
            Button('token').type(ButtonType.Normal)
              .backgroundColor(this.config.cloudflareTunnelMode === 'token' ? '#2f6fed' : '#444444')
              .fontColor(Color.White)
              .onClick(() => {
                this.editConfig((cfg: ServerConfig) => { cfg.cloudflareTunnelMode = 'token'; });
              })
          }
          if (this.config.cloudflareTunnelMode === 'token') {
            TextInput({ text: this.config.cloudflareTunnelToken, placeholder: 'Cloudflare tunnel token' })
              .onChange((value: string) => {
                this.editConfig((cfg: ServerConfig) => { cfg.cloudflareTunnelToken = value.trim(); });
              })
          }
        } else if (this.config.tunnelProvider === 'arc') {
          TextInput({ text: this.config.arcTunnelBaseAddress, placeholder: 'Tunnel service base address' })
            .onChange((value: string) => {
              this.editConfig((cfg: ServerConfig) => { cfg.arcTunnelBaseAddress = value.trim(); });
            })
        }
        if (this.tunnelState !== 'disconnected') {
          Text(`Tunnel status: ${this.tunnelState}${this.tunnelUrl.length > 0 ? ' - ' + this.tunnelUrl : ''}`)
            .fontSize(12)
            .fontColor(this.tunnelState === 'connected' ? '#8ab4f8' : '#ffdf8a')
            .width('100%')
        }
        if (this.tunnelMessage.length > 0) {
          Text(this.tunnelMessage).fontSize(12).fontColor('#ffdf8a').width('100%')
        }
      }
      this.sectionTitle('Downloads')
      Text(`File size limit (MB): ${this.config.fileSizeLimitMb}`).fontSize(13).fontColor('#888888').width('100%')
      TextInput({ text: `${this.config.fileSizeLimitMb}`, placeholder: '1-500' })
        .type(InputType.Number)
        .onChange((value: string) => {
          const parsed = Number.parseInt(value, 10);
          if (Number.isFinite(parsed) && parsed >= 1 && parsed <= 500) {
            this.editConfig((cfg: ServerConfig) => { cfg.fileSizeLimitMb = parsed; });
          }
        })
      this.toggleRow('Allow HTTP downloads', this.config.allowHttpDownloads, (checked: boolean) => {
        this.editConfig((cfg: ServerConfig) => { cfg.allowHttpDownloads = checked; });
      })
      this.toggleRow('Allow unverified HTTPS certificates', this.config.allowUnverifiedHttpsCerts, (checked: boolean) => {
        this.editConfig((cfg: ServerConfig) => { cfg.allowUnverifiedHttpsCerts = checked; });
      })
      this.toggleRow('Block local network downloads', this.config.blockLocalNetworkDownloads, (checked: boolean) => {
        this.editConfig((cfg: ServerConfig) => { cfg.blockLocalNetworkDownloads = checked; });
      })
      TextInput({ text: `${this.config.downloadTimeoutSeconds}`, placeholder: 'Download timeout seconds' })
        .type(InputType.Number)
        .onChange((value: string) => {
          const parsed = Number.parseInt(value, 10);
          if (Number.isFinite(parsed) && parsed >= 1 && parsed <= 600) {
            this.editConfig((cfg: ServerConfig) => { cfg.downloadTimeoutSeconds = parsed; });
          }
        })
      Button('Save settings')
        .margin({ top: 10, bottom: 10 })
        .onClick(() => {
          this.saveSettings();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  privacySection() {
    Column({ space: 6 }) {
      this.sectionTitle('Privacy Mode')
      Text('Detects personal data in tool results and hides it before it reaches the AI provider. Placeholders reverse to real values when used in tool arguments. Screenshots and inline images are not masked.')
        .fontSize(12)
        .fontColor('#888888')
        .width('100%')
      this.toggleRow('Enable Privacy Mode', this.config.privacy.enabled, (checked: boolean) => {
        this.editPrivacy((privacy: PrivacyConfig) => { privacy.enabled = checked; });
      })
      this.toggleRow('Pseudonymize with placeholders (off = full redaction)', this.config.privacy.pseudonymize, (checked: boolean) => {
        this.editPrivacy((privacy: PrivacyConfig) => { privacy.pseudonymize = checked; });
      })
      Text('Placeholder format').fontSize(13).fontColor('#888888').width('100%')
      Row({ space: 8 }) {
        ForEach(PLACEHOLDER_FORMATS, (format: string) => {
          Button(format)
            .type(ButtonType.Normal)
            .backgroundColor(this.config.privacy.placeholderFormat === format ? '#2f6fed' : '#444444')
            .fontColor(Color.White)
            .onClick(() => {
              this.editPrivacy((privacy: PrivacyConfig) => { privacy.placeholderFormat = format; });
            })
        }, (format: string) => format)
      }
      this.sectionTitle('Protected categories')
      ForEach(ALL_PRIVACY_CATEGORIES, (category: string) => {
        this.toggleRow(category, this.privacyCategories.includes(category), (checked: boolean) => {
          this.togglePrivacyCategory(category, checked);
        })
      }, (category: string) => category)
      Text('Names and addresses require the on-device model, which is not available on HarmonyOS.')
        .fontSize(12)
        .fontColor('#888888')
        .width('100%')
      Button('Save privacy settings')
        .margin({ top: 10, bottom: 10 })
        .onClick(() => {
          this.saveSettings();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  toolsSection() {
    Column({ space: 4 }) {
      this.sectionTitle('MCP Tools')
      Text('Disabled tools are hidden from tools/list and rejected by tools/call.')
        .fontSize(12)
        .fontColor('#888888')
        .width('100%')
      ForEach(this.toolNames, (tool: string) => {
        Row({ space: 8 }) {
          Text(tool).fontSize(13).layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: !this.config.disabledTools.includes(tool) })
            .onChange((checked: boolean) => {
              this.toggleDisabledTool(tool, !checked);
            })
        }
        .width('100%')
        .padding({ top: 2, bottom: 2 })
      }, (tool: string) => tool)
      Button('Save tool permissions')
        .margin({ top: 10, bottom: 10 })
        .onClick(() => {
          this.saveSettings();
        })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  logsSection() {
    Column({ space: 4 }) {
      this.sectionTitle('Server Logs')
      Row({ space: 8 }) {
        Button('Refresh').onClick(() => this.refresh())
        Button('Clear logs').onClick(() => {
          getAppController().clearLogs();
          this.refresh();
        })
      }
      ForEach(this.logs, (line: string, index: number) => {
        Text(`${index + 1}. ${line}`)
          .fontSize(11)
          .width('100%')
          .padding({ top: 1, bottom: 1 })
      }, (line: string, index: number) => `${index}:${line}`)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        Text('MobileMCP')
          .fontSize(22)
          .fontWeight(FontWeight.Bold)
        Text(`Status: ${this.status}`)
          .fontSize(14)
          .fontColor('#888888')
          .layoutWeight(1)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      Row({ space: 4 }) {
        this.tabButton('Server', 'server')
        this.tabButton('Settings', 'settings')
        this.tabButton('Privacy', 'privacy')
        this.tabButton('Tools', 'tools')
        this.tabButton('Logs', 'logs')
      }
      .width('100%')
      Scroll() {
        Column({ space: 4 }) {
          if (this.activeTab === 'server') {
            this.serverSection()
          } else if (this.activeTab === 'settings') {
            this.settingsSection()
          } else if (this.activeTab === 'privacy') {
            this.privacySection()
          } else if (this.activeTab === 'tools') {
            this.toolsSection()
          } else {
            this.logsSection()
          }
        }
        .width('100%')
        .padding(8)
      }
      .layoutWeight(1)
      .width('100%')
      .backgroundColor('#1e1e1e')
      .borderRadius(8)
    }
    .padding(12)
    .width('100%')
    .height('100%')
    .backgroundColor('#121212')
  }
}
