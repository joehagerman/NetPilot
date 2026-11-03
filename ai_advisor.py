import asyncio
import re
import apple_fm_sdk as fm

# In-memory session store for multi-turn chat with the Foundation Model
_ACTIVE_SESSIONS = {}

def get_or_create_session(session_id="default"):
    if session_id not in _ACTIVE_SESSIONS:
        model = fm.SystemLanguageModel()
        _ACTIVE_SESSIONS[session_id] = {
            "model": model,
            "session": fm.LanguageModelSession(model=model),
            "history": []
        }
    return _ACTIVE_SESSIONS[session_id]

async def _get_fm_analysis_async(diag_dict):
    try:
        model = fm.SystemLanguageModel()
        is_avail, reason = model.is_available()
        if not is_avail:
            return f"Apple Foundation Model currently unavailable: {reason}"

        session = fm.LanguageModelSession(model=model)

        prompt = f"""You are a senior macOS Network Systems Engineer running as an on-device AI model in Apple Intelligence.
Analyze this live macOS network telemetry:
- Location / Environment Detected: {diag_dict.get('environment')}
- Active Interface: {diag_dict.get('interface')} (IP: {diag_dict.get('ip')}, Gateway: {diag_dict.get('gateway')})
- Wi-Fi SSID: {diag_dict.get('wifi_ssid')} (Channel: {diag_dict.get('channel')}, SNR: {diag_dict.get('snr')} dB)
- Active DNS: {diag_dict.get('dns_servers')}
- Ping Edge Latency: {diag_dict.get('ping_edge_ms')} ms (Loss: {diag_dict.get('packet_loss_edge')}%)
- Low Data Mode Active: {diag_dict.get('is_constrained')}
- Hardware Priority: {diag_dict.get('service_order')}
- Printers Found: {len(diag_dict.get('printers', []))}

Provide a concise 2 to 3 sentence diagnostic summary explaining:
1. The health of the current connection.
2. The primary bottleneck or risk (e.g. bufferbloat, captive portal, printer unreachability, or hotspot Low Data Mode).
3. The recommended action."""

        response = await session.respond(prompt=prompt)
        return str(response).strip()
    except Exception as e:
        return f"Apple Foundation Model error: {str(e)}"

def get_fm_analysis(diag_dict):
    try:
        return asyncio.run(_get_fm_analysis_async(diag_dict))
    except Exception as e:
        return f"Analysis unavailable: {str(e)}"

async def _assess_connected_environment_async(diag, scan):
    try:
        model = fm.SystemLanguageModel()
        session = fm.LanguageModelSession(model=model)

        ssid = diag.get("wifi_ssid") or "Current Network"
        speed = diag.get("speed_mbps") or "Unknown"
        ms = diag.get("ping_edge_ms") or "Unknown"
        bts = [f"{b['name']} ({b['rssi']} dBm)" for b in scan.get("bluetooth_devices", [])]
        printers_online = [p['name'] for p in diag.get('printers', []) if 'Online' in p.get('status', '')]
        airprints = diag.get("nearby_airprint_printers", [])

        prompt = f"""You are NetPilot's on-device network systems advisor running on Apple Silicon.
Context:
- Currently Connected Network: {ssid}
- Live Download Speed: {speed} Mbps ({diag.get('speed_rating')})
- Ping Latency: {ms} ms ({diag.get('latency_rating')})
- Wi-Fi Radio Signal: {diag.get('signal_rating')} on {diag.get('channel_rating')}
- Alternatives: iPhone Hotspot (Bluetooth in range: {', '.join(bts) or 'None'}), Wired Dock (Unplugged).
- Visible Wi-Fi Networks in Air: {len(scan.get('scanned_wifis', []))} total.
- Office Printers Reachable: {printers_online or 'None (all office printers 10.240.4.x offline)'}.
- Local AirPrint Printers: {airprints or 'None discovered on this network'}.

Provide an insightful, plain-English assessment formatted into 4 clear bullet points:
1. Fastest Option Verdict: Compare your active connection ({speed} Mbps, {ms} ms) with your iPhone cellular hotspot and wired Ethernet.
2. Connection Optimization: Recommend verifying resilient DNS and bufferbloat tuning.
3. Printers Status: Explain where your known printers are and why none are on this hotel network.
4. What's Around Me: Explain in simple terms the radio environment (visible Wi-Fi and Bluetooth devices)."""

        response = await session.respond(prompt=prompt)
        return str(response).strip()
    except Exception as e:
        return f"Assessment error: {str(e)}"

def assess_connected_environment(diag, scan):
    try:
        return asyncio.run(_assess_connected_environment_async(diag, scan))
    except Exception as e:
        return f"Assessment unavailable: {str(e)}"

async def _generate_clickable_plan_async(scan_data):
    try:
        model = fm.SystemLanguageModel()
        session = fm.LanguageModelSession(model=model)

        wifis = [f"{w['ssid']} ({w['signal']} dBm, Ch {w['channel']})" for w in scan_data.get('scanned_wifis', [])[:8]]
        bts = [f"{b['name']} ({b['rssi']} dBm)" for b in scan_data.get('bluetooth_devices', [])]
        saved = scan_data.get('known_networks', [])[:8]

        prompt = f"""You are an on-device macOS network systems engineer running on Apple Silicon.
The user wants a 100% automated connection plan.
Hardware Scan:
- Visible Wi-Fi Networks in Air: {', '.join(wifis) or 'None visible'}
- Bluetooth Devices in Range: {', '.join(bts) or 'None'}
- Saved Known Networks: {', '.join(saved)}
- Ethernet Ports Active: {scan_data.get('ethernet_active') or 'None'}
- Time: {scan_data.get('time_str')}

Formulate 3 distinct, one-click connection options.
Respond ONLY with a valid JSON object matching this schema:
{{
  "situation": "A 1-sentence description of where the user is and the radio environment.",
  "options": [
    {{
      "id": "1",
      "title": "Short Title (e.g. Connect to Hotel Wi-Fi)",
      "badge": "e.g. Recommended (-57 dBm)",
      "reason": "1-sentence reason why this is optimal.",
      "action": "hotel, phone, work, airplane, or cafe",
      "target_ssid": "SSID name if applicable or null"
    }},
    {{
      "id": "2",
      "title": "Short Title",
      "badge": "e.g. Cellular Alternative",
      "reason": "1-sentence reason.",
      "action": "phone, hotel, work, airplane, or cafe",
      "target_ssid": "SSID or null"
    }},
    {{
      "id": "3",
      "title": "Short Title",
      "badge": "e.g. Office / Work",
      "reason": "1-sentence reason.",
      "action": "work, hotel, phone, airplane, or cafe",
      "target_ssid": "SSID or null"
    }}
  ]
}}"""

        response = await session.respond(prompt=prompt)
        text = str(response).strip()
        # Clean JSON if wrapped in markdown code blocks
        if "```" in text:
            m = re.search(r"```(?:json)?(.*?)```", text, re.DOTALL)
            if m:
                text = m.group(1).strip()
        data = json.loads(text)
        return data
    except Exception as e:
        # Fallback to high-confidence deterministic synthesis if model JSON has syntax error
        wifis = scan_data.get('scanned_wifis', [])
        top_wifi = wifis[0]['ssid'] if wifis else "Hotel Wi-Fi"
        return {
            "situation": f"Detected {len(wifis)} visible Wi-Fi networks in range. Strongest signal: {top_wifi}.",
            "options": [
                {
                    "id": "1",
                    "title": f"Connect to {top_wifi}",
                    "badge": "Recommended (Strongest Signal)",
                    "reason": "Highest signal strength with automated DNS fallback to stop bufferbloat.",
                    "action": "hotel",
                    "target_ssid": top_wifi
                },
                {
                    "id": "2",
                    "title": "Connect to iPhone Personal Hotspot",
                    "badge": "Cellular Companion",
                    "reason": "Routes through cellular with upload sync throttling to prevent stalls.",
                    "action": "phone",
                    "target_ssid": "iPhone"
                },
                {
                    "id": "3",
                    "title": "Office Work & Printers Mode",
                    "badge": "Subnet 10.240.4.x",
                    "reason": "Prioritizes Ethernet dock and un-jams HP & Canon office printers.",
                    "action": "work",
                    "target_ssid": "MDA Employee"
                }
            ]
        }

def generate_clickable_plan(scan_data):
    try:
        return asyncio.run(_generate_clickable_plan_async(scan_data))
    except Exception as e:
        return {
            "situation": "Local spectrum scanned successfully.",
            "options": [
                {"id": "1", "title": "Connect to Local Wi-Fi", "badge": "Recommended", "reason": "Auto-optimizes DNS and IPv6.", "action": "hotel", "target_ssid": None},
                {"id": "2", "title": "Connect to iPhone Hotspot", "badge": "Cellular", "reason": "Silences cloudd sync.", "action": "phone", "target_ssid": "iPhone"},
                {"id": "3", "title": "Office Work Mode", "badge": "Printers", "reason": "Mounts corporate printers.", "action": "work", "target_ssid": "MDA Employee"}
            ]
        }

async def _analyze_offline_options_async(ctx):
    try:
        model = fm.SystemLanguageModel()
        session = fm.LanguageModelSession(model=model)

        prompt = f"""You are NetPilot's offline on-device AI engine running locally on Apple Silicon.
The user is completely OFFLINE (Wi-Fi is {ctx.get('wifi_power')}).

Here is the local hardware and context gathered without internet:
- Wi-Fi Power: {ctx.get('wifi_power')}
- Active Wired Ethernet Ports: {ctx.get('ethernet_active') or 'None detected'}
- Bluetooth Devices in Range: {ctx.get('bluetooth_devices') or 'None detected'}
- Saved Preferred Networks: {', '.join(ctx.get('known_networks', [])[:10])}
- Active Work Apps Running: {', '.join(ctx.get('active_work_apps', [])) or 'None'}
- Current Time: {ctx.get('time_str')}

Based on this evidence and historical travel/work patterns, formulate:
1. Where the user most likely is right now.
2. The top 3 connection options (e.g. Hotel Wi-Fi, iPhone Hotspot, Work Dock/MDA Employee, Flight).
3. Ask the user 2 quick clarifying questions to confirm what they want to connect to and optimize.

Keep your response direct, structured, and helpful."""

        response = await session.respond(prompt=prompt)
        return str(response).strip()
    except Exception as e:
        return f"Apple Foundation Model offline analysis error: {str(e)}"

def analyze_offline_options(ctx):
    try:
        return asyncio.run(_analyze_offline_options_async(ctx))
    except Exception as e:
        return f"Offline analysis unavailable: {str(e)}"

async def _chat_with_fm_async(session_id, user_message, ctx):
    try:
        sess_data = get_or_create_session(session_id)
        session = sess_data["session"]

        prompt = f"""[Offline Network Triage Context: Wi-Fi={ctx.get('wifi_power')}, Known Networks={ctx.get('known_networks')}, Ethernet={ctx.get('ethernet_active')}]
User message: "{user_message}"

Respond concisely as an Apple Silicon on-device systems engineer.
If the user indicates they want to connect to hotel, flight, phone, work, or cafe, explicitly include the command tag:
[ACTION:hotel], [ACTION:airplane], [ACTION:phone], [ACTION:work], or [ACTION:cafe] so NetPilot can execute the connection immediately."""

        response = await session.respond(prompt=prompt)
        return str(response).strip()
    except Exception as e:
        return f"Error during offline conversation: {str(e)}"

def chat_with_fm(session_id, user_message, ctx):
    try:
        return asyncio.run(_chat_with_fm_async(session_id, user_message, ctx))
    except Exception as e:
        return f"Chat unavailable: {str(e)}"
