//go:build android

package main

// Android app UIDs cannot enumerate interfaces through netlink or /proc/net.
// This supplies tsnet's synthetic interface and Android DNS implementation;
// unlike tailscale-android, it does not register or require VpnService.
import _ "tailscale.com/feature/androidbin"
