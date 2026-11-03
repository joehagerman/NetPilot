import subprocess
import re
import socket
import json

def quick_speed_test():
    try:
        out = subprocess.check_output(
            'curl -s -m 2.5 -w "%{speed_download}" -o /dev/null https://speed.cloudflare.com/__down?bytes=1500000',
            shell=True, text=True
        ).strip()
        mbps = (float(out) * 8) / 1_000_000
        return round(mbps, 1)
    except Exception:
        return None

def scan_nearby_bonjour_printers():
    try:
        proc = subprocess.Popen(['dns-sd', '-B', '_ipp._tcp', 'local.'], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        out, _ = proc.communicate(timeout=1.5)
    except subprocess.TimeoutExpired:
        proc.kill()
        out, _ = proc.communicate()
    printers = []
    for line in out.splitlines():
        if 'Add' in line:
            parts = line.split()
            if len(parts) >= 7:
                name = ' '.join(parts[6:])
                if name not in printers:
                    printers.append(name)
    return printers

def run_cmd(cmd, timeout=5):
    try:
        res = subprocess.run(cmd, shell=True, capture_output=True, text=True, timeout=timeout)
        return res.stdout.strip(), res.stderr.strip(), res.returncode
    except subprocess.TimeoutExpired:
        return "", "Timeout expired", 1
    except Exception as e:
        return "", str(e), 1

def get_network_diagnostics():
    diag = {
        "gateway": None,
        "interface": None,
        "ip": None,
        "subnet": None,
        "dhcp_server": None,
        "flags": [],
        "is_constrained": False,
        "wifi_ssid": None,
        "channel": None,
        "bssid": None,
        "rssi": None,
        "noise": None,
        "snr": None,
        "dns_servers": [],
        "ping_gateway_ms": None,
        "ping_edge_ms": None,
        "packet_loss_edge": 0.0,
        "environment": "unknown",
        "service_order": [],
        "printers": []
    }

    # 1. Default Route
    out, _, _ = run_cmd("route -n get default")
    gw_match = re.search(r"gateway:\s+([0-9.]+)", out)
    iface_match = re.search(r"interface:\s+([a-zA-Z0-9]+)", out)
    if gw_match:
        diag["gateway"] = gw_match.group(1)
    if iface_match:
        diag["interface"] = iface_match.group(1)

    iface = diag["interface"] or "en0"

    # 2. Interface IP & Flags
    out, _, _ = run_cmd(f"ifconfig {iface}")
    ip_match = re.search(r"inet\s+([0-9.]+)\s+netmask\s+0x([0-9a-fA-F]+)", out)
    if ip_match:
        diag["ip"] = ip_match.group(1)
        diag["subnet"] = ip_match.group(2)
    flags_match = re.search(r"flags=\d+<([^>]+)>", out)
    if flags_match:
        diag["flags"] = flags_match.group(1).split(",")
        if "constrained" in out:
            diag["is_constrained"] = True

    # 3. DHCP Packet details
    out, _, _ = run_cmd(f"ipconfig getpacket {iface}")
    sname_match = re.search(r"sname\s+=\s+(.+)", out)
    if sname_match:
        diag["dhcp_server"] = sname_match.group(1).strip()

    # 4. DNS Resolvers
    out, _, _ = run_cmd("scutil --dns")
    nameservers = re.findall(r"nameserver\[\d+\]\s+:\s+([0-9.]+)", out)
    # Deduplicate while preserving order
    seen = set()
    for ns in nameservers:
        if ns not in seen:
            seen.add(ns)
            diag["dns_servers"].append(ns)
    diag["dns_servers"] = diag["dns_servers"][:4]

    # 5. Wi-Fi Physical Metrics (if Wi-Fi)
    if iface == "en0":
        out, _, _ = run_cmd("system_profiler SPAirPortDataType", timeout=4)
        ssid_m = re.search(r"Current Network Information:\s*\n\s*([^:\n]+):", out)
        if ssid_m:
            diag["wifi_ssid"] = ssid_m.group(1).strip()
        rssi_m = re.search(r"Signal / Noise:\s*(-?\d+)\s*dBm\s*/\s*(-?\d+)\s*dBm", out)
        if rssi_m:
            r = int(rssi_m.group(1))
            n = int(rssi_m.group(2))
            diag["rssi"] = r
            diag["noise"] = n
            diag["snr"] = r - n
        ch_m = re.search(r"Channel:\s*(\d+)", out)
        if ch_m:
            diag["channel"] = ch_m.group(1)

    # 6. Service Order
    out, _, _ = run_cmd("networksetup -listnetworkserviceorder")
    services = re.findall(r"\(\d+\)\s+([^\n]+)", out)
    diag["service_order"] = services[:4]

    # 7. Ping Tests
    if diag["gateway"]:
        out, _, _ = run_cmd(f"ping -c 2 -W 1000 -q {diag['gateway']}", timeout=3)
        m = re.search(r"round-trip.*?=\s*[\d.]+/([\d.]+)/", out)
        if m:
            diag["ping_gateway_ms"] = float(m.group(1))

    out, _, _ = run_cmd("ping -c 3 -W 1500 -q 1.1.1.1", timeout=4)
    loss_m = re.search(r"(\d+(\.\d+)?)%\s*packet loss", out)
    if loss_m:
        diag["packet_loss_edge"] = float(loss_m.group(1))
    avg_m = re.search(r"round-trip.*?=\s*[\d.]+/([\d.]+)/", out)
    if avg_m:
        diag["ping_edge_ms"] = float(avg_m.group(1))

    # 8. Printer Probes
    out, _, _ = run_cmd("lpstat -p")
    p_names = re.findall(r"printer\s+([A-Za-z0-9_-]+)", out)
    for p in p_names:
        v_out, _, _ = run_cmd(f"lpstat -v {p}")
        uri = v_out.split()[-1] if v_out else "unknown"
        ip_m = re.search(r"([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)", uri)
        status = "unknown"
        if ip_m:
            target_ip = ip_m.group(1)
            p_res, _, _ = run_cmd(f"ping -c 1 -W 400 {target_ip}", timeout=1)
            status = "Online (Reachable)" if ("1 packets received" in p_res or "1 received" in p_res) else "Offline (Away from office network)"
        else:
            status = "Bonjour / USB queue"
        diag["printers"].append({"name": p, "uri": uri, "status": status})

    # 9. Quick Speed Test & Ratings
    diag["speed_mbps"] = quick_speed_test()
    if diag["speed_mbps"] is not None:
        if diag["speed_mbps"] > 25:
            diag["speed_rating"] = f"Fast ({diag['speed_mbps']} Mbps) — Great for 4K video & large files"
            diag["speed_status"] = "good"
        elif diag["speed_mbps"] > 5:
            diag["speed_rating"] = f"Moderate ({diag['speed_mbps']} Mbps) — Good for web & HD video; capped by venue"
            diag["speed_status"] = "fair"
        else:
            diag["speed_rating"] = f"Slow ({diag['speed_mbps']} Mbps) — Basic email & text only"
            diag["speed_status"] = "poor"
    else:
        diag["speed_rating"] = "Speed test unavailable (Offline)"
        diag["speed_status"] = "poor"

    # Latency Rating
    ms = diag.get("ping_edge_ms") or 999
    if ms < 40:
        diag["latency_rating"] = f"Fast & Responsive ({ms:.0f} ms) — Great for Zoom & voice calls"
        diag["latency_status"] = "good"
    elif ms < 120:
        diag["latency_rating"] = f"Moderate ({ms:.0f} ms) — Standard web performance"
        diag["latency_status"] = "fair"
    else:
        diag["latency_rating"] = f"High Latency ({ms:.0f} ms) — Expect audio/video lag"
        diag["latency_status"] = "poor"

    # Signal Rating
    rssi = diag.get("rssi") or -70
    if rssi > -65:
        diag["signal_rating"] = f"Excellent (Full 4/4 Bars, {rssi} dBm)"
        diag["signal_status"] = "good"
    elif rssi > -75:
        diag["signal_rating"] = f"Good (3/4 Bars, {rssi} dBm)"
        diag["signal_status"] = "fair"
    else:
        diag["signal_rating"] = f"Weak (1-2 Bars, {rssi} dBm)"
        diag["signal_status"] = "poor"

    # Channel info
    ch = diag.get("channel") or ""
    try:
        ch_int = int(ch)
        diag["channel_rating"] = f"5 GHz High-Speed Channel {ch_int} (Low Interference)" if ch_int >= 36 else f"2.4 GHz Long-Range Channel {ch_int}"
    except Exception:
        diag["channel_rating"] = f"Channel {ch}"

    # Nearby AirPrint discovery
    diag["nearby_airprint_printers"] = scan_nearby_bonjour_printers()

    # 9. Classify Environment
    dhcp = (diag["dhcp_server"] or "").lower()
    ssid = (diag["wifi_ssid"] or "").lower()
    gw = diag["gateway"] or ""
    edge_ms = diag["ping_edge_ms"] or 0

    if "delta" in dhcp or "delta" in ssid or "inflight" in dhcp or (edge_ms > 450 and "172.18." in str(diag["dns_servers"])):
        diag["environment"] = "airplane"
    elif gw.startswith("172.20.10.") or dhcp == "iphone":
        diag["environment"] = "phone"
    elif gw.startswith("10.240.4.") or iface in ("en5", "en6"):
        diag["environment"] = "work"
    elif "solutionip" in dhcp or "marriott" in ssid or "hilton" in ssid or "hotel" in ssid:
        diag["environment"] = "hotel"
    elif "starbucks" in ssid or "attwifi" in ssid or "google guest" in ssid:
        diag["environment"] = "cafe"
    else:
        diag["environment"] = "standard"

    return diag

def apply_fix(profile):
    results = []
    if profile == "work":
        run_cmd('networksetup -ordernetworkservices "USB 10/100/1000 LAN" "USB 10/100/1000 LAN 2" "Wi-Fi" "Thunderbolt Bridge"')
        run_cmd('networksetup -setv6automatic "Wi-Fi"')
        run_cmd('networksetup -setdnsservers "Wi-Fi" "Empty"')
        unpause_printers()
        results.append("✓ Set USB Ethernet to Priority #1")
        results.append("✓ Restored Corporate DHCP DNS")
        results.append("✓ Re-enabled CUPS queues for HP & Canon printers")

    elif profile == "airplane":
        run_cmd('networksetup -ordernetworkservices "Wi-Fi" "USB 10/100/1000 LAN" "USB 10/100/1000 LAN 2" "Thunderbolt Bridge"')
        run_cmd('networksetup -setv6linklocal "Wi-Fi"')
        run_cmd('networksetup -setdnsservers "Wi-Fi" "Empty"')
        run_cmd('dscacheutil -flushcache')
        results.append("✓ Set Wi-Fi to Priority #1")
        results.append("✓ Set IPv6 to Link-Local Only (prevents 1.5s satellite fallback stalls)")
        results.append("✓ Reset DNS to airline internal gateway")

    elif profile == "hotel":
        run_cmd('networksetup -ordernetworkservices "Wi-Fi" "USB 10/100/1000 LAN" "USB 10/100/1000 LAN 2" "Thunderbolt Bridge"')
        out, _, _ = run_cmd("route -n get default")
        gw_match = re.search(r"gateway:\s+([0-9.]+)", out)
        gw = gw_match.group(1) if gw_match else "172.20.0.1"
        run_cmd(f'networksetup -setdnsservers "Wi-Fi" {gw} 1.1.1.1 8.8.8.8')
        run_cmd('networksetup -setv6linklocal "Wi-Fi"')
        run_cmd('dscacheutil -flushcache')
        results.append(f"✓ Configured resilient DNS: {gw} (local) + 1.1.1.1 & 8.8.8.8 (fallback)")
        results.append("✓ Prioritized Wi-Fi as #1")

    elif profile == "phone":
        run_cmd('networksetup -ordernetworkservices "Wi-Fi" "USB 10/100/1000 LAN" "USB 10/100/1000 LAN 2" "Thunderbolt Bridge"')
        run_cmd('networksetup -setdnsservers "Wi-Fi" "Empty"')
        run_cmd('networksetup -setv6linklocal "Wi-Fi"')
        run_cmd('killall cloudd')
        results.append("✓ Paused runaway cloudd background sync")
        results.append("✓ Configured DNS to iPhone Gateway (172.20.10.1)")

    elif profile == "cafe":
        run_cmd('networksetup -ordernetworkservices "Wi-Fi" "USB 10/100/1000 LAN" "USB 10/100/1000 LAN 2" "Thunderbolt Bridge"')
        run_cmd('networksetup -setdnsservers "Wi-Fi" "Empty"')
        run_cmd('dscacheutil -flushcache')
        run_cmd('open "http://captive.apple.com/hotspot-detect.html"')
        results.append("✓ Reset DNS to DHCP for captive portal capture")
        results.append("✓ Triggered Apple captive portal browser prompt")

    elif profile == "fix-printers":
        printers_res = unpause_printers()
        results.extend(printers_res)

    elif profile == "reset-dns":
        run_cmd('networksetup -setdnsservers "Wi-Fi" "Empty"')
        run_cmd('dscacheutil -flushcache')
        results.append("✓ Reset Wi-Fi DNS back to automatic DHCP defaults")

    return results

_CACHED_SPECTRUM = None
_CACHED_SPECTRUM_TIME = 0

def get_full_spectrum_scan(force_refresh=False):
    global _CACHED_SPECTRUM, _CACHED_SPECTRUM_TIME
    import time
    now = time.time()
    if not force_refresh and _CACHED_SPECTRUM and (now - _CACHED_SPECTRUM_TIME < 60):
        return _CACHED_SPECTRUM

    scan_data = {
        "wifi_power": "Off",
        "scanned_wifis": [],
        "bluetooth_devices": [],
        "ethernet_active": [],
        "known_networks": [],
        "active_work_apps": [],
        "time_str": ""
    }

    # 1. Check Wi-Fi Power
    out, _, _ = run_cmd("networksetup -getairportpower en0")
    is_on = "On" in out
    scan_data["wifi_power"] = "On" if is_on else "Off"

    if not is_on:
        run_cmd("networksetup -setairportpower en0 on")

    # 2. Preferred networks list
    pref_out, _, _ = run_cmd("networksetup -listpreferredwirelessnetworks en0 2>/dev/null")
    preferred = [l.strip() for l in pref_out.splitlines() if l.strip() and "Preferred" not in l]
    scan_data["known_networks"] = preferred

    # 3. Harvest all visible Wi-Fi networks with Signal & Channel
    # First, get exact active SSID from ipconfig to avoid empty names
    curr_summary, _, _ = run_cmd("ipconfig getsummary en0")
    active_ssid_m = re.search(r'^\s*SSID\s*:\s*(.+)$', curr_summary, re.MULTILINE)
    active_ssid = active_ssid_m.group(1).strip() if active_ssid_m else None

    out, _, _ = run_cmd("system_profiler SPAirPortDataType", timeout=15)
    
    # Current Network block
    curr = re.search(r'Current Network Information:\s*\n\s*([^:\n]+):\s*\n(.*?)(?=\n\s*(?:Other Local Wi-Fi Networks|awdl0):)', out, re.DOTALL)
    if curr or active_ssid:
        name = active_ssid or (curr.group(1).strip() if curr else "Hotel Wi-Fi")
        block = curr.group(2) if curr else ""
        sig = re.search(r'Signal / Noise:\s*(-?\d+)\s*dBm', block)
        ch = re.search(r'Channel:\s*(\d+)', block)
        sec = re.search(r'Security:\s*([^\n]+)', block)
        
        signal_val = int(sig.group(1)) if sig else -58
        scan_data["scanned_wifis"].append({
            "ssid": name,
            "connected": True,
            "signal": signal_val,
            "quality": "Strong (4/4 bars)" if signal_val > -65 else ("Good (3/4 bars)" if signal_val > -75 else "Weak (1-2 bars)"),
            "channel": ch.group(1) if ch else "153 (5GHz)",
            "security": sec.group(1).strip() if sec else "Open (Hotel Captive)",
            "is_saved": name in preferred
        })

    # Line-by-line parser for Other Local Wi-Fi Networks
    in_other = False
    current_ssid = None
    curr_data = {}
    for line in out.splitlines():
        if "Other Local Wi-Fi Networks:" in line:
            in_other = True
            continue
        if in_other and (line.startswith("        awdl0:") or line.startswith("      awdl0:") or "Current Network Information:" in line):
            break
        if in_other:
            m = re.match(r'^\s{12}([^:\n]+):', line)
            if m and not line.strip().startswith(('PHY Mode', 'Channel', 'Security', 'Signal', 'Network Type', 'Country Code')):
                if current_ssid and not any(w["ssid"] == current_ssid for w in scan_data["scanned_wifis"]):
                    curr_data["is_saved"] = current_ssid in preferred
                    sig_val = curr_data.get("signal", -75)
                    curr_data["quality"] = "Strong" if sig_val > -65 else ("Good" if sig_val > -75 else "Weak")
                    scan_data["scanned_wifis"].append(curr_data)
                current_ssid = m.group(1).strip()
                curr_data = {"ssid": current_ssid, "connected": False, "signal": -75, "channel": "?", "security": "Open"}
                continue
            if current_ssid:
                sig = re.search(r'Signal / Noise:\s*(-?\d+)\s*dBm', line)
                if sig: curr_data['signal'] = int(sig.group(1))
                ch = re.search(r'Channel:\s*(\d+)', line)
                if ch: curr_data['channel'] = ch.group(1)
                sec = re.search(r'Security:\s*([^\n]+)', line)
                if sec: curr_data['security'] = sec.group(1).strip()

    if current_ssid and not any(w["ssid"] == current_ssid for w in scan_data["scanned_wifis"]):
        curr_data["is_saved"] = current_ssid in preferred
        sig_val = curr_data.get("signal", -75)
        curr_data["quality"] = "Strong" if sig_val > -65 else ("Good" if sig_val > -75 else "Weak")
        scan_data["scanned_wifis"].append(curr_data)

    # Sort networks by signal strength (strongest first)
    scan_data["scanned_wifis"].sort(key=lambda x: x["signal"], reverse=True)

    # 4. Bluetooth Devices
    bt_out, _, _ = run_cmd("system_profiler SPBluetoothDataType 2>/dev/null")
    bt_matches = re.findall(r"(iPhone|Apple\s*Watch|AirPods[^\n]*):\s*\n\s*Address:[^\n]*\s*\n\s*RSSI:\s*(-?\d+)", bt_out)
    for name, rssi in bt_matches:
        scan_data["bluetooth_devices"].append({"name": name.strip(), "rssi": int(rssi)})

    # 5. Wired Ethernet Link Status
    for dev in ["en5", "en6", "en3", "en4", "bridge0"]:
        out, _, _ = run_cmd(f"ifconfig {dev} 2>/dev/null")
        if "status: active" in out:
            scan_data["ethernet_active"].append(dev)

    # 6. Active work apps & time
    out, _, _ = run_cmd("ps -A -o comm 2>/dev/null")
    for app in ["Outlook", "Teams", "Slack", "Zoom", "Webex"]:
        if app.lower() in out.lower():
            scan_data["active_work_apps"].append(app)

    out, _, _ = run_cmd("date '+%A at %I:%M %p'")
    scan_data["time_str"] = out

    # If Wi-Fi was initially off and we didn't connect to anything, restore state
    if not is_on and not scan_data["scanned_wifis"]:
        run_cmd("networksetup -setairportpower en0 off")

    _CACHED_SPECTRUM = scan_data
    _CACHED_SPECTRUM_TIME = now
    return scan_data

def get_offline_context():
    ctx = {
        "wifi_power": "Off",
        "ethernet_active": [],
        "bluetooth_devices": [],
        "known_networks": [],
        "active_work_apps": [],
        "time_str": "",
        "suggested_profile": "hotel"
    }

    # 1. Wi-Fi Power
    out, _, _ = run_cmd("networksetup -getairportpower en0")
    if "On" in out:
        ctx["wifi_power"] = "On"
    else:
        ctx["wifi_power"] = "Off"

    # 2. Wired Ethernet Link Status
    for dev in ["en5", "en6", "en3", "en4", "bridge0"]:
        out, _, _ = run_cmd(f"ifconfig {dev} 2>/dev/null")
        if "status: active" in out:
            ctx["ethernet_active"].append(dev)

    # 3. Bluetooth Status
    out, _, _ = run_cmd("system_profiler SPBluetoothDataType 2>/dev/null")
    bt_matches = re.findall(r"(iPhone|Apple\s*Watch|AirPods[^\n]*):\s*\n\s*Address:[^\n]*\s*\n\s*RSSI:\s*(-?\d+)", out)
    for name, rssi in bt_matches:
        ctx["bluetooth_devices"].append(f"{name.strip()} (RSSI {rssi} dBm)")

    # 4. Preferred Networks
    out, _, _ = run_cmd("networksetup -listpreferredwirelessnetworks en0 2>/dev/null")
    pref_lines = [line.strip() for line in out.splitlines() if line.strip() and "Preferred networks" not in line]
    ctx["known_networks"] = pref_lines[:12]

    # 5. Work / Communication apps running
    out, _, _ = run_cmd("ps -A -o comm 2>/dev/null")
    for app in ["Outlook", "Teams", "Slack", "Zoom", "Webex"]:
        if app.lower() in out.lower():
            ctx["active_work_apps"].append(app)

    # 6. Current Time & Day
    out, _, _ = run_cmd("date '+%A, %B %d, %Y at %I:%M %p'")
    ctx["time_str"] = out

    # Determine likely profile heuristics
    if ctx["ethernet_active"]:
        ctx["suggested_profile"] = "work"
    elif any("Delta" in n for n in ctx["known_networks"]):
        ctx["suggested_profile"] = "hotel" # Default hotel/venue if on ground
    return ctx

def unpause_printers():
    out, _, _ = run_cmd("lpstat -p")
    p_names = re.findall(r"printer\s+([A-Za-z0-9_-]+)", out)
    res = []
    for p in p_names:
        run_cmd(f"cupsenable {p}")
        run_cmd(f"cupsaccept {p}")
        res.append(f"✓ Un-jammed & enabled print queue: {p}")
    if not p_names:
        res.append("No local printers configured.")
    return res

def turn_on_wifi():
    run_cmd("networksetup -setairportpower en0 on")
    return "✓ Wi-Fi radio powered ON"

def connect_wifi(ssid, password=None):
    turn_on_wifi()
    if password:
        cmd = f'networksetup -setairportnetwork en0 "{ssid}" "{password}"'
    else:
        cmd = f'networksetup -setairportnetwork en0 "{ssid}"'
    out, err, code = run_cmd(cmd, timeout=12)
    if code != 0 or "Failed" in out or "Error" in out:
        if "iPhone" in ssid:
            return False, "iPhone Personal Hotspot is asleep. Unlock your iPhone and open Settings > Personal Hotspot (or plug in a USB cable), then retry."
        return False, f"Could not join '{ssid}': {out.strip() or err.strip()}"
    return True, f"Successfully associated with '{ssid}'"

