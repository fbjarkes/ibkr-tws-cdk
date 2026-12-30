# ibkr-tws-cdk

An Ubuntu workstation for Interactive Brokers TWS, deployed with TypeScript CDK.

- **TwsFoundation:** single public subnet in `eu-north-1a`, retained encrypted 50 GiB gp3 data disk, daily snapshots at 02:00 UTC with seven retained. Stack termination protection is enabled.
- **TwsDesktop:** Ubuntu 24.04 amd64, On-Demand `m7i.xlarge` (4 vCPU / 16 GiB), encrypted disposable 20 GiB root disk, XFCE/xrdp, OpenSSH, LibreOffice, Firefox, Neovim, Herdr, Python and uv.
- Public SSH and RDP accept only `IP_ADDRESS/32`. Tailscale is installed for optional private access; the TWS API has no inbound rule. EC2 requires IMDSv2.
- `/srv/tws/home` is mounted at `/home/trader`. Home files survive desktop rebuilds; root-installed software, account passwords and SSH host keys do not. The data disk must remain in its AZ and attach to only one desktop.

## Architecture

The diagram shows the current CDK configuration. TWS is installed manually. The optional S3 mount uses the EC2 instance role.

```mermaid
flowchart TB
  client["Win11 / Debian / macOS<br/>RDP / SSH clients · allowed public IPv4"]
  dev["Developer workstation<br/>Git · CDK · AWS CLI"]
  ib["Interactive Brokers<br/>External service"]

  subgraph account["AWS account"]
    iam["AWS IAM<br/>EC2 instance role + instance profile<br/>Separate DLM service role"]
    subgraph region["AWS Region: eu-north-1 — Stockholm"]
      cf["AWS CloudFormation<br/>TwsFoundation + TwsDesktop"]
      assets["Amazon S3<br/>IbkrTwsToolkit asset bucket<br/>Provisioning scripts and files"]
      s3["Amazon S3 — optional existing bucket<br/>YOUR_BUCKET / watchlists<br/>Instance role · full object access"]
      ssm["AWS Systems Manager<br/>Session Manager / Run Command"]
      dlm["Amazon Data Lifecycle Manager<br/>Daily snapshots at 02:00 UTC"]
      snapshots["Amazon EBS snapshots<br/>Retain seven daily snapshots"]
        subgraph vpc["Amazon VPC — single-AZ subnet layout"]
          igw["Internet Gateway<br/>Public subnet route: 0.0.0.0/0"]
          subgraph subnet["Public subnet — eu-north-1a · no NAT gateway"]
            subgraph sg["Security group attached to EC2 ENI<br/>Inbound: TCP 3389 + 22 from IP_ADDRESS/32 · Outbound: all"]
              ec2["Amazon EC2 — m7i.xlarge<br/>Ubuntu 24.04 · 4 vCPU · 16 GiB<br/>Public IPv4 · IMDSv2 required<br/>xrdp / XFCE · OpenSSH · Herdr · Tailscale<br/>TWS installed manually · LibreOffice · browser<br/>SSM Agent · s3fs"]
            end
          end
        end
        root["Amazon EBS — encrypted gp3 · 20 GiB<br/>Root OS disk · eu-north-1a<br/>Deleted with desktop instance"]
        data["Amazon EBS — encrypted gp3 · 50 GiB<br/>eu-north-1a · Home and TWS files<br/>Retained across desktop rebuilds"]
    end
  end

  dev -->|"Deploy infrastructure"| cf
  dev -->|"Publish provisioning asset"| assets
  dev -->|"AWS-authenticated recovery and commands"| ssm
  cf -.->|"Provision / manage"| ec2
  cf -.->|"Provision / retain"| data
  client <-->|"RDP TLS · 3389 / SSH · 22<br/>Source IP_ADDRESS/32 only"| igw
  igw <--> ec2
  client <-.->|"Tailscale after enrollment · SSH/RDP<br/>Encrypted tunnel or relay via Internet Gateway"| ec2
  ec2 <-->|"Outbound network path via Internet Gateway"| ib
  ec2 -->|"HTTPS via Internet Gateway<br/>Download provisioning asset"| assets
  ec2 <-->|"HTTPS via Internet Gateway<br/>Optional s3fs mount"| s3
  ec2 -->|"Outbound HTTPS via Internet Gateway"| ssm
  iam -.->|"Temporary role credentials"| ec2
  iam -.->|"Snapshot permissions"| dlm
  ec2 --- root
  ec2 --- data
  dlm -.->|"Snapshot tagged data volume"| data
  dlm --> snapshots
```

See [the detailed architecture documentation](docs/architecture.md) for stack ownership, resource lifecycle, and access details.

## Setup and deploy

Requires Node.js 22 or newer supported LTS, npm, AWS CLI v2, PowerShell 7 and OpenSSH. Authenticate profile `poweruser`; deployment requires CloudFormation, EC2, IAM role creation/passing, DLM and CDK asset permissions.

```powershell
npm ci
# On a fresh clone only; preserve an existing .env:
Copy-Item .env.example .env
```

Edit local `.env` (Git-ignored):

```dotenv
IP_ADDRESS=203.0.113.10
SSH_PUBLIC_KEYS_FILE=~/.ssh/id_ed25519.pub
```

Use your **client's public IPv4**, not a LAN or EC2 address. Only IPv4 or `/32` is accepted. The key file can contain multiple public keys; comments are stripped and private keys are never uploaded. Keep the matching private keys on your SSH clients. `~/` expands to your home; relative paths resolve from the repository.

Defaults are in `config/workstation.json`; optional `config/local.json` overrides are Git-ignored. The AMI is pinned; blank `amiId` opts into Canonical's current Ubuntu image and may cause future replacement. EBS volumes can grow but cannot shrink in place.

```powershell
npm run build
npm test
npm run synth
# Bootstrap once per environment, if IbkrTwsToolkit does not already exist:
npx cdk bootstrap aws://YOUR_ACCOUNT_ID/eu-north-1 --toolkit-stack-name IbkrTwsToolkit --qualifier ibkrtws --profile poweruser
npx cdk diff --all --profile poweruser
npx cdk deploy --all --profile poweruser --require-approval never
```

`--require-approval never` skips CDK security-change prompts. Review the diff first. Deployment waits up to 40 minutes for first-boot provisioning. Builds, tests and synthesis alone do not deploy resources. The toolkit bucket stores provisioning assets; changing its name/qualifier requires a migration.

## Connect: SSH, sudo and RDP

### Lifecycle: PowerShell

- Run these commands from the repository with AWS profile `poweruser` authenticated.

```powershell
.\scripts\workstation.ps1 status
.\scripts\workstation.ps1 start
.\scripts\workstation.ps1 stop
.\scripts\workstation.ps1 down
npx cdk deploy TwsDesktop --profile poweruser --require-approval never
```

- `status` and `start` run `cdk diff` (20–60 s) and print `DEPLOY NEEDED` with the changed resources when local code differs from the deployed stack; `start` checks while the instance boots. The check only warns. Add `-SkipDeployCheck` to skip it.
- `start` waits for EC2 health checks; desktop services may need longer.
- `stop` requests normal OS shutdown and waits, even with applications running.
- `down` stops EC2, then confirms desktop-stack deletion while retaining the foundation/data disk.
- Redeploy `TwsDesktop` to rebuild the desktop from the retained data disk.
- Save work first; unsaved changes can be lost during shutdown.
- Stopping is not hibernation, and no daily shutdown schedule is configured.
- EBS, snapshots and CDK assets still incur storage charges while stopped.

### Lifecycle: Linux

- Use the same helper through PowerShell 7: `pwsh ./scripts/workstation.ps1 status`.
- Alternatively, use AWS CLI directly:

```bash
SSH uses public keys only; direct root SSH is disabled. No account password or AWS credentials are needed for direct SSH. SSM remains an optional fallback, not part of routine administration.

On Win11, open `mstsc`, connect to the current EC2 public IP, and log in as `trader` using the RDP password. Choose Xorg if prompted. xrdp starts at boot; the XFCE session starts on login. Validate the self-signed certificate. Disconnecting preserves the session; logging out ends it.

Windows PowerShell one-liner using the current session's environment variable (replace the example IP):

```powershell
$env:RDP_IP='203.0.113.10'; mstsc.exe "/v:$env:RDP_IP" /prompt
```

Enter `trader` and the RDP password in the login dialog; leave **Remember me** unchecked. `mstsc` cannot read a username/password from environment variables or accept a password argument.

On Debian/Linux, use FreeRDP 3 (`sudo apt install freerdp3-x11`). This one-liner looks up the current public IP from the stack:

```bash
export AWS_PROFILE=poweruser AWS_DEFAULT_REGION=eu-north-1
INSTANCE_ID=$(aws cloudformation describe-stacks --stack-name TwsDesktop --query "Stacks[0].Outputs[?OutputKey=='InstanceId'].OutputValue | [0]" --output text)
RDHOST=$(aws ec2 describe-instances --instance-ids "$INSTANCE_ID" --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
xfreerdp /v:$RDHOST /u:trader /p:"$RDP_PASSWORD" /cert-ignore +clipboard
```

To stop and wait for normal OS shutdown:

### SSH and sudo: all clients

- Connect through Tailscale with the private key matching `SSH_PUBLIC_KEYS_FILE`.

```bash
ssh -i ~/.ssh/id_ed25519 trader@ibkr-tws
sudo -i
```

- `sudo` is passwordless; direct root SSH and SSH password authentication are disabled.
- Use the current public IP instead of `ibkr-tws` when connecting without Tailscale.
- Reboot preserves the public IP; stop/start or recreation can change it.
- Verify new SSH host keys after rebuilding before updating `known_hosts`.

### Remote desktop

- Start the workstation and connect your client to the same Tailscale network.
- Enroll new instances using the [Tailscale setup](#tailscale) below.
- Once per new root disk, SSH in and run `sudo passwd trader` to set the RDP password.
- Replace `<PASS>` below with that password; setting a local `.env` value does not change it on EC2.
- Validate the server certificate and select **Xorg** if prompted.

#### Windows

```powershell
cmdkey /generic:TERMSRV/ibkr-tws /user:trader /pass:"<PASS>"; mstsc /v:ibkr-tws
```

- The command saves the password in Windows Credential Manager.
- Remove it with `cmdkey /delete:TERMSRV/ibkr-tws`.
- For a double-click connection, copy `clients/ibkr-tws.rdp` to the desktop. It sets 24-bit colour (see below), clipboard and resizing, and uses the saved password. Plain `mstsc /v:ibkr-tws` uses 32-bit colour unless you change it under Show Options → Display → Colors and save.

For lower latency, open the tuned connection file instead: `mstsc scripts\ibkr-tws.rdp`. `mstsc` has almost no command-line performance switches, so the settings live in the file:

- Fixed 1920x1080 window at 24-bit colour; no dynamic resolution or smart sizing.
- Connection type LAN with network/bandwidth auto-detection off. xrdp 0.9 has no UDP transport or auto-detect support, so mstsc otherwise sometimes picks conservative settings.
- Wallpaper, themes, animations, font smoothing, full-window drag, desktop composition and sound off. Only the clipboard is redirected.
- Without Tailscale, change `full address` to the current public IP. On a slow link, set `connection type:i:4` (broadband high) or `session bpp:i:16` (about half the bandwidth, with some colour banding).
- Credentials saved with `cmdkey` above are used; otherwise mstsc prompts.

#### Linux
```bash
TRADER_PASS='<PASS>'
xfreerdp3 /v:ibkr-tws /u:trader /p:"$TRADER_PASS" /bpp:24 +clipboard /dynamic-resolution
```
- Install FreeRDP 3 with `sudo apt install freerdp3-x11` where available.
- Leave the domain empty; omit `/p:` to enter the password interactively.
- `/p:` exposes the password in the client process arguments.
- For a double-click launcher, run `install -m 755 clients/ibkr-tws.desktop ~/Desktop/`. It opens a terminal for the password prompt; keep it open while connected. KDE may ask once to trust it.

#### macOS

- Add a PC named `ibkr-tws` in Windows App and connect as `trader` with the RDP password.

#### RDP client configuration
- xrdp starts at boot; XFCE starts on desktop login.
- Without Tailscale, replace `ibkr-tws` with the current public IP; your client must match `IP_ADDRESS/32`.
- Close the client to preserve running applications; logging out ends the desktop.
- **Use 24-bit colour on every client.** xrdp 0.9 reattaches to a running desktop only when the user and colour depth both match. A client with a different depth (for example `mstsc` at its default 32-bit) gets a new desktop, which exits at once because XFCE is already running: see [Lost RDP desktop](#lost-rdp-desktop).

**Keep `/bpp:24`.** At the default 32-bit colour, Ubuntu's xrdp 0.9 sends planar-compressed bitmaps that FreeRDP 3 rejects: the session drops right after login with `planar_decompress failed`. If 24-bit still fails, try `/bpp:16` or `-compression`. The certificate, `BB_ERROR_BLOB`, `messageChannelId` and keycode warnings are harmless.

##### RDP responsiveness

- **Network path:** over Tailscale, run `tailscale ping ibkr-tws`. `via DERP(...)` means relayed traffic with extra latency; the public-IP route may then be faster.
- **Client:** a fixed size sends fewer pixels than `/dynamic-resolution`. Turn off sound and visual extras: `xfreerdp3 /v:ibkr-tws /u:trader /bpp:24 +clipboard /size:1920x1080 /network:broadband-high /audio-mode:2 -wallpaper -themes`. `/bpp:16` halves bandwidth, with some colour banding.
- **Provisioned server tuning:** XFCE window compositing is turned off at each login (`/etc/xdg/autostart/tws-xfwm4-no-compositing.desktop`), xrdp uses a 4 MiB TCP send buffer (`tcp_send_buffer_bytes` in `provision/bootstrap.sh`), and `/etc/sysctl.d/90-xrdp.conf` raises `net.core.wmem_max` to 8 MiB to allow it. To keep compositing, remove that autostart file from `provision/files/rootfs/etc/xdg/autostart/` and from the instance (overlay removals are not applied automatically).
- **In the session:** turn off the XFCE screensaver/locker, use a flat theme without animations, and turn off Firefox smooth scrolling.

## IBKR TWS

### Installation and Setup

- Install TWS manually as `trader` under `~/Jts`; automatic installation/startup is not configured.
- Enable socket API clients and restrict access to localhost.
- Complete IBKR login/MFA interactively.

### Performance Tuning

- **Reduce desktop workload:** close unused charts, windows, and layouts to minimize memory and CPU usage.
- **Java heap size:** TWS performance improves significantly with appropriate JVM heap allocation. Set via Global Configuration → General. For typical API usage:
  - Recommended: `-Xms512m -Xmx2048m` (512 MB initial, 2 GB max)
  - Light usage: `-Xms256m -Xmx1024m` (256 MB initial, 1 GB max)
  - Heavy data/chart usage: `-Xms1024m -Xmx4096m` (1 GB initial, 4 GB max)
- **Garbage collection tuning:** for low-latency API work, consider `-XX:+UseG1GC -XX:MaxGCPauseMillis=50` to reduce GC pause times.
- **Other JVM flags:** `-XX:-TieredCompilation` disables tiered compilation (faster startup, lower overhead); `-XX:+AlwaysPreTouch` pre-allocates heap memory (more predictable latency).
- **Memory allocation:** leave sufficient RAM for the OS and other applications. Monitor with `free -h` or system tools. See [IBKR memory guidance](https://www.interactivebrokers.com/docs/third-party-integrations/tws-settings/memory-allocation).
- **Network optimization:** if using RDP, higher latency can degrade responsiveness; provisioning already sets a 4 MiB xrdp send buffer and raises `net.core.wmem_max` to 8 MiB. See [RDP responsiveness](#rdp-responsiveness) for client settings.

## Herdr

Herdr is installed at `~/.local/bin/herdr`, pinned by version and checksum in `provision/herdr-release.json`. Run it directly on the workstation, or connect from a client with Herdr installed. Agent credentials and automatic Herdr startup are not configured.

To connect from a client, first add an SSH host alias to `~/.ssh/config`:

```sshconfig
Host tws-workstation
  HostName ibkr-tws          # Tailscale MagicDNS name, Tailscale IP or EC2 public IP
  User trader
  IdentityFile ~/.ssh/id_ed25519
  IdentitiesOnly yes
```

Check it with `ssh tws-workstation`, then register the workstation in Herdr:

```bash
herdr machine add tws-workstation --label <label>
```

You can also connect without registering it: `herdr --remote tws-workstation`.

## Python and uv

Provisioning installs Ubuntu Python 3, `python` as its alias, pip, venv, development headers and build tools. uv/uvx install system-wide in `/usr/local/bin`, pinned by version and SHA-256 in `provision/uv-release.json`. The installer does not change user shell profiles or replace Ubuntu's Python.

```bash
python --version
python3 --version
uv --version
cd ~/trading-bot
uv sync
uv run python --version
```

`uv sync` uses the project's Python requirement and lockfile, creating `.venv` as needed. Use virtual environments for dependencies rather than installing into the Ubuntu-managed Python. Project-specific Python versions can be managed with uv; system Python remains Ubuntu's default.

## Command-line tools

glow renders Markdown in the terminal: `glow README.md`, or `glow` to browse Markdown files in the current directory. It installs system-wide in `/usr/local/bin`, pinned by version and SHA-256 in `provision/glow-release.json`, along with its man page and bash completion.

## Tailscale

- Provisioning installs Tailscale and starts `tailscaled`; enrollment is manual.
- On each new instance, connect over public SSH and run:

```bash
sudo tailscale up --hostname=ibkr-tws --ssh=false
tailscale ip -4
tailscale status
```

- Open the displayed login URL and approve the device if required.
- Sign your clients into the same tailnet and enable MagicDNS for `ibkr-tws`.
- Allow TCP 22 and 3389 in the tailnet access policy.
- `--ssh=false` preserves ordinary OpenSSH key authentication and passwordless sudo.
- Enrollment survives stop/start but must be repeated after root-disk recreation.
- Remove stale devices after rebuilding and check device key expiry in the admin console.
- See the [Tailscale CLI reference](https://tailscale.com/docs/reference/tailscale-cli/up) for enrollment options.

## Update IP, packages and services

Edit `.env` or provisioning files, then:

```powershell
npx cdk diff TwsDesktop --profile poweruser
npx cdk deploy TwsDesktop --profile poweruser --require-approval never
```

| Change                                      | Result                                                                                                            |
| ------------------------------------------- | ----------------------------------------------------------------------------------------------------------------- |
| Only `IP_ADDRESS` in `.env`                 | Updates SSH/RDP rules in place; no EC2 restart or replacement.                                                    |
| Packages, keys, files, hooks or S3 settings | Updates user data; CloudFormation can stop/start the existing EBS-backed instance. Configuration applies at boot. |
| AMI, AZ or other immutable infrastructure   | May require replacement; inspect the diff.                                                                        |

CDK rereads `.env` on every invocation; file values override inherited environment variables. Run the normal app, not a stale `--app cdk.out`. AWS API access lets you deploy a new client IP even while SSH/RDP is blocked.

Save work before provisioning updates. CDK can report **conditional replacement** for user-data changes; EBS-backed instances restart for that change. `tws-config-update.service` applies changed configuration using IMDSv2, records a successful hash, and retries failures on the next boot. Unchanged boots skip provisioning. Existing root files, passwords and host keys survive these in-place updates. Stack completion does not confirm the asynchronous apply: check its journal.

| File/directory                  | Purpose                                                                                                     |
| ------------------------------- | ----------------------------------------------------------------------------------------------------------- |
| `provision/packages.txt`        | Apt packages, one per line, e.g. `neovim`. Removing an entry does not uninstall it.                         |
| `provision/files/rootfs/`       | Root overlay: `etc/example.conf` becomes `/etc/example.conf`; existing directory permissions are preserved. |
| `provision/hooks/pre-install/`  | Root scripts before packages and data mounts.                                                               |
| `provision/hooks/post-install/` | Root scripts after packages, mounts and files.                                                              |
| `provision/hooks/first-use/`    | Once per persistent disk; completion marker written on success.                                             |
| `provision/hooks/every-boot/`   | Root scripts at every boot, after persistent mounts.                                                        |
| `~/.config/autostart/`          | Trader's GUI startup applications.                                                                          |

Hooks run alphabetically and must be idempotent. Use `runuser -u trader -- ...` for user commands. Add custom systemd unit files through the overlay and enable them in a post-install hook. Removed overlay files are not automatically deleted. Keep secrets out of provisioning assets and Git.

## S3 mount
- With S3 already configured, mount and verify the bucket using the existing service:

```bash
sudo systemctl start tws-s3fs
findmnt /mnt/watchlists
ls /mnt/watchlists
```

- The service mounts the configured bucket/prefix at `/mnt/watchlists` automatically at boot.
- s3fs uses temporary EC2 role credentials; no password file or Parameter Store secret is needed.
- If unconfigured, set `bucket` in Git-ignored `config/local.json`, then deploy `TwsDesktop`.
- Defaults use prefix `watchlists`; the role grants object access only within the configured prefix.
- Set `s3ReadWrite: false` for read-only access; bucket administration remains excluded.
- Changing the bucket/prefix requires deployment to update both IAM and mount settings.
- S3 is not POSIX storage; avoid concurrent edits and verify important saves.

## Troubleshooting

```bash
sudo journalctl -u tws-config-update.service -b
sudo tail -n 50 /var/log/tws-bootstrap.log
sudo systemctl status ssh xrdp tws-s3fs
```

First-boot logs are also in `/var/log/cloud-init-output.log`. For older installations with a root-owned `~/.local` (Neovim permission errors), run `sudo chown trader:trader /home/trader/.local`. The installer now repairs ownership of both `.local` and `.local/bin` before checking the Herdr binary.

The EC2 logical ID is pinned to preserve its deployed identity. Older instances predating the boot updater need a one-time SSH installation of that service before migration. Do not rename foundation constructs or change the data disk's AZ casually.

### Lost RDP desktop

When xrdp's session manager restarts, it forgets every running desktop. Those desktops keep running but you can't reconnect to them, and a new login opens a fresh desktop. Typically the new desktop closes about a second after login: FreeRDP logs `ERRINFO_LOGOFF_BY_USER`. Connecting with a different colour depth from the running desktop has the same effect; in that case, reconnect with the original depth instead (`sudo grep -i bpp /var/log/xrdp-sesman.log | tail` shows it) to keep TWS. Run these steps over SSH, not from inside an RDP desktop.

1. List the desktops and the time xrdp's session manager last started:

   ```bash
   systemctl show xrdp-sesman -p ActiveEnterTimestamp
   ps -o pid,lsession,lstart,args -C Xorg,xfce4-session
   ```

   A desktop whose `STARTED` time is earlier than `ActiveEnterTimestamp` is lost. Ignore the `Xorg :0` line with session `-`, because that's the local login screen.

2. Kill the lost desktop, using the ID from the `SESSION` column:

   ```bash
   sudo loginctl terminate-session <SESSION>
   ```

Don't kill a desktop that started after `ActiveEnterTimestamp`: that's the one you can still reconnect to.

## References

- [Detailed architecture](docs/architecture.md)
- [EC2 user-data update behavior](https://docs.aws.amazon.com/AWSCloudFormation/latest/TemplateReference/aws-resource-ec2-instance.html#cfn-ec2-instance-userdata)
- [s3fs options](https://github.com/s3fs-fuse/s3fs-fuse/blob/master/doc/man/s3fs.1.in)
- [Herdr installation](https://herdr.dev/docs/install/) and [remote access](https://herdr.dev/docs/persistence-remote/)

- [Tailscale Linux installation](https://tailscale.com/docs/install/linux)

## OS security alternative

See [security setup and validation](docs/security.md) for this branch's local-only monitoring configuration.
