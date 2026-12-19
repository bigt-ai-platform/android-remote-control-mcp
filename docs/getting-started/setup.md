# Set up the phone

Once the app is installed, it needs the accessibility service before it can do anything, a few optional permissions for the tools that use them, the tunnel so a client can reach it from anywhere (on by default with the free end-to-end encrypted tunnel), and a running server, and the Server tab shows a warning card until the required permission is granted: its Enable button opens Android's accessibility settings directly, and the same switch is also in Settings, Permissions.

## The accessibility service

The app cannot work without its accessibility service, which reads the screen, performs the actions and takes the screenshots, so turn it on in Android's accessibility settings, where the app is listed among the installed services.

If the switch is greyed out, which happens on Android 13 and later when the app was downloaded on the phone, tap it once, then open Android's Settings, Apps, MobileMCP, tap the menu at the top right, choose Allow restricted settings and confirm, and the switch works, the notification listener included.

## Optional permissions

Notifications are optional and recommended, since sign-in approvals from Claude, ChatGPT, Gemini, Kimi or any other OAuth client arrive as notifications that you tap to check a 2-digit code and approve, while without this permission the pending requests still appear as a card on the Server screen, which works just as well.

The Camera, Microphone, Location, Contacts, Calls and Calendar permissions, and Installed app list on the phones that have it, turn on the tools that need them, and the app works without any of them, with only the dependent tools turned off until they are granted, while [the permissions page](../guides/permissions.md) lists every permission and what it is for. If you plan to use the file tools, Settings, Storage is where you add folders beyond the built-in ones, through the system file picker, and choose for each one whether the tools may write and delete.

## Remote access and tunnels

A tunnel gives the phone a public HTTPS address that works from anywhere, which is what Claude.ai, ChatGPT and Gemini need to reach it, since they connect from the internet and not from your network, and the app offers three, the free end-to-end encrypted tunnel of the project, Cloudflare and ngrok.

Remote access is on by default with the free end-to-end encrypted tunnel, which needs no account or token: the first time, the app asks to set it up, and tapping Continue gives the phone its own name and a public certificate, which takes about 10 to 30 seconds, so TLS ends on the phone itself and the service that relays the connections cannot read them.

The free E2E tunnel works with the signed builds of the Releases page. Cloudflare Quick Tunnels, which need no account either and give the phone a random `*.trycloudflare.com` address that lasts as long as the tunnel, and ngrok are the other providers, both offered in Settings, Tunnel, where an existing install that never changed the provider keeps Cloudflare; both end TLS on their own servers and can read everything that passes through. [Reaching the server](../guides/remote-access.md) describes them and the ways that need no tunnel at all, such as Tailscale and the local network.

## Start the server

Go back to the Server tab and tap Start, and once the server runs the tab shows its public address, such as `https://<random>.trycloudflare.com/mcp` (or `https://<name>.d.arc-tunnel.io/mcp` with the free E2E tunnel), together with the bearer token, while the Settings tab shows the Pair with bigt.ai card whose button copies the base URL and opens bigt.ai's Mobile page to pair with the pairing code shown below it, and Claude.ai, ChatGPT and Gemini can still add the phone manually with its public address, so the last step is [connecting an online agent](connect-online-agents.md), or [a desktop or coding agent](connect-desktop-and-coding-agents.md) such as Claude Code.
