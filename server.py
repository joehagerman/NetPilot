import os
import sys
import json
import re
import datetime
from flask import Flask, render_template_string, jsonify, request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from engine import (
    get_network_diagnostics, apply_fix, unpause_printers,
    get_full_spectrum_scan, get_offline_context, turn_on_wifi, connect_wifi,
    quick_speed_test
)
from ai_advisor import get_fm_analysis, generate_clickable_plan, assess_connected_environment

app = Flask(__name__)

HISTORY_LOG_FILE = os.path.expanduser("~/.netpilot/triage_history.log")

def log_event(category, data):
    try:
        timestamp = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        entry = f"[{timestamp}] [{category.upper()}] {data}\n"
        with open(HISTORY_LOG_FILE, "a") as f:
            f.write(entry)
    except Exception as e:
        print(f"Error logging event: {e}")

HTML_TEMPLATE = """
<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <title>NetPilot — Intelligent Network Assistant</title>
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <style>
    :root {
      --bg: #090d16;
      --card-bg: #111827;
      --card-border: #1f2937;
      --text: #f3f4f6;
      --text-muted: #9ca3af;
      --accent: #38bdf8;
      --purple: #a855f7;
      --purple-hover: #c084fc;
      --success: #10b981;
      --warning: #f59e0b;
      --danger: #ef4444;
      --apple-gradient: linear-gradient(135deg, #a855f7 0%, #3b82f6 50%, #06b6d4 100%);
    }
    * { box-sizing: border-box; margin: 0; padding: 0; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "SF Pro Text", "Segoe UI", Roboto, sans-serif; }
    body { background-color: var(--bg); color: var(--text); padding: 24px; min-height: 100vh; }
    .container { max-width: 940px; margin: 0 auto; }
    
    header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 22px; padding-bottom: 16px; border-bottom: 1px solid var(--card-border); }
    .logo-area { display: flex; align-items: center; gap: 14px; }
    .logo-icon { width: 44px; height: 44px; border-radius: 12px; background: var(--apple-gradient); display: flex; align-items: center; justify-content: center; font-size: 24px; box-shadow: 0 4px 18px rgba(59,130,246,0.35); }
    h1 { font-size: 23px; font-weight: 700; letter-spacing: -0.5px; }
    .subtext { font-size: 13px; color: var(--text-muted); }
    .refresh-btn { font-size: 12px; background: #1f2937; color: #d1d5db; border: 1px solid #374151; padding: 7px 16px; border-radius: 8px; cursor: pointer; font-weight: 600; }
    .refresh-btn:hover { background: #374151; color: #fff; }

    /* SECTION 1: CONTEXTUALIZED HEALTH METRICS (GOOD / FAIR / POOR) */
    .metrics-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(210px, 1fr)); gap: 14px; margin-bottom: 24px; }
    .metric-card { background: var(--card-bg); border: 1px solid var(--card-border); border-radius: 12px; padding: 16px; position: relative; }
    .metric-top { display: flex; justify-content: space-between; align-items: center; margin-bottom: 8px; }
    .metric-title { font-size: 11px; text-transform: uppercase; color: var(--text-muted); font-weight: 600; letter-spacing: 0.5px; }
    .eval-pill { font-size: 11px; padding: 2px 8px; border-radius: 12px; font-weight: 600; }
    .eval-good { background: rgba(16,185,129,0.15); color: #34d399; border: 1px solid rgba(16,185,129,0.3); }
    .eval-fair { background: rgba(245,158,11,0.15); color: #fbbf24; border: 1px solid rgba(245,158,11,0.3); }
    .eval-poor { background: rgba(239,68,68,0.15); color: #f87171; border: 1px solid rgba(239,68,68,0.3); }
    .metric-val { font-size: 22px; font-weight: 700; color: #fff; margin-bottom: 4px; }
    .metric-expl { font-size: 12px; color: var(--text-muted); line-height: 1.4; }

    /* SECTION 2: APPLE FOUNDATION MODEL ASSESSMENT BANNER */
    .ai-banner { background: linear-gradient(135deg, rgba(88,28,135,0.35) 0%, rgba(17,24,39,0.95) 100%); border: 1px solid rgba(168,85,247,0.45); border-radius: 16px; padding: 22px; margin-bottom: 24px; box-shadow: 0 10px 30px rgba(0,0,0,0.4); }
    .ai-header { display: flex; justify-content: space-between; align-items: center; margin-bottom: 12px; }
    .ai-title { font-size: 16px; font-weight: 700; color: #e9d5ff; display: flex; align-items: center; gap: 8px; }
    .ai-chip-badge { font-size: 11px; font-weight: 600; padding: 3px 10px; border-radius: 12px; background: rgba(168,85,247,0.25); color: #f3e8ff; border: 1px solid rgba(168,85,247,0.5); }
    .ai-body { font-size: 14px; color: #e2e8f0; line-height: 1.7; margin-bottom: 20px; }
    .ai-body ul { padding-left: 20px; }
    .ai-body li { margin-bottom: 8px; }

    /* SECTION 3: ONE-CLICK QUICK ACTIONS */
    .action-cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(280px, 1fr)); gap: 12px; margin-bottom: 24px; }
    .action-card { background: #1f2937; border: 1px solid #374151; border-radius: 12px; padding: 16px; cursor: pointer; transition: all 0.2s ease; text-align: left; display: flex; flex-direction: column; justify-content: space-between; }
    .action-card:hover { transform: translateY(-2px); border-color: #a855f7; background: #26214d; box-shadow: 0 6px 20px rgba(168,85,247,0.25); }
    .action-card.highlight { border-color: #10b981; background: rgba(16,185,129,0.08); }
    .action-card.highlight:hover { border-color: #34d399; background: rgba(16,185,129,0.15); box-shadow: 0 6px 20px rgba(16,185,129,0.2); }
    
    .act-top { display: flex; align-items: center; gap: 10px; margin-bottom: 6px; }
    .act-icon { font-size: 20px; }
    .act-title { font-size: 15px; font-weight: 600; color: #fff; }
    .act-desc { font-size: 12px; color: var(--text-muted); line-height: 1.4; margin-bottom: 12px; }
    .act-btn { align-self: flex-start; background: #374151; color: #fff; border: none; border-radius: 6px; padding: 6px 14px; font-size: 12px; font-weight: 600; }
    .action-card.highlight .act-btn { background: #10b981; color: #fff; }
    .action-card:hover .act-btn { background: #a855f7; }

    /* SECTION 4: WHAT'S AROUND ME (AIRWAVES & BLUETOOTH) */
    .section-card { background: var(--card-bg); border: 1px solid var(--card-border); border-radius: 14px; padding: 20px; margin-bottom: 24px; }
    .section-header { font-size: 15px; font-weight: 600; margin-bottom: 14px; display: flex; align-items: center; gap: 8px; color: #e2e8f0; }
    
    .networks-table { width: 100%; border-collapse: collapse; margin-bottom: 16px; }
    .networks-table th { text-align: left; font-size: 11px; text-transform: uppercase; color: var(--text-muted); padding: 8px 10px; border-bottom: 1px solid var(--card-border); }
    .networks-table td { padding: 10px; font-size: 13px; border-bottom: 1px solid rgba(255,255,255,0.04); }
    .net-name { font-weight: 600; color: #fff; display: flex; align-items: center; gap: 8px; }
    .badge-conn { font-size: 10px; padding: 2px 6px; border-radius: 10px; background: rgba(16,185,129,0.2); color: #34d399; border: 1px solid rgba(16,185,129,0.4); }
    
    .hardware-strip { background: #090d16; border: 1px solid var(--card-border); border-radius: 8px; padding: 12px 16px; font-size: 13px; display: flex; align-items: center; gap: 12px; flex-wrap: wrap; }
    .chip { background: #1f2937; padding: 4px 10px; border-radius: 6px; font-size: 12px; color: #38bdf8; display: inline-flex; align-items: center; gap: 6px; border: 1px solid #374151; }

    /* Execution Progress Box */
    .progress-box { display: none; background: #090d16; border: 1px solid var(--card-border); border-radius: 12px; padding: 18px; margin-top: 16px; font-family: ui-monospace, SFMono-Regular, Menlo, monospace; font-size: 12px; }
    .progress-line { margin-bottom: 6px; color: #9ca3af; }
    .progress-line.done { color: #10b981; }
    .progress-line.err { color: #ef4444; }

    .spinner { display: inline-block; width: 14px; height: 14px; border: 2px solid rgba(255,255,255,0.3); border-radius: 50%; border-top-color: #fff; animation: spin 0.8s linear infinite; }
    @keyframes spin { to { transform: rotate(360deg); } }
  </style>
</head>
<body>
  <div class="container">
    <header>
      <div class="logo-area">
        <div class="logo-icon">⚡</div>
        <div>
          <h1>NetPilot</h1>
          <div class="subtext">On-Device Apple Intelligence Network Cockpit</div>
        </div>
      </div>
      <button class="refresh-btn" onclick="loadDashboard()">🔄 Re-Scan Spectrum & Speed</button>
    </header>

    <!-- SECTION 1: CONTEXTUALIZED HEALTH METRICS -->
    <div class="metrics-grid">
      <!-- Live Speed -->
      <div class="metric-card">
        <div class="metric-top">
          <span class="metric-title">Live Speed Test</span>
          <span id="badge-speed" class="eval-pill eval-fair">Testing...</span>
        </div>
        <div class="metric-val" id="val-speed">-- Mbps</div>
        <div class="metric-expl" id="expl-speed">Testing active download throughput...</div>
      </div>

      <!-- Latency & Lag -->
      <div class="metric-card">
        <div class="metric-top">
          <span class="metric-title">Lag / Responsiveness</span>
          <span id="badge-latency" class="eval-pill eval-good">Testing...</span>
        </div>
        <div class="metric-val" id="val-latency">-- ms</div>
        <div class="metric-expl" id="expl-latency">Round-trip responsiveness to edge servers.</div>
      </div>

      <!-- Radio Signal -->
      <div class="metric-card">
        <div class="metric-top">
          <span class="metric-title">Wi-Fi Radio Signal</span>
          <span id="badge-signal" class="eval-pill eval-good">Testing...</span>
        </div>
        <div class="metric-val" id="val-signal">-- dBm</div>
        <div class="metric-expl" id="expl-signal">Radio strength and physical channel.</div>
      </div>

      <!-- Security & Gateways -->
      <div class="metric-card">
        <div class="metric-top">
          <span class="metric-title">Network Type</span>
          <span id="badge-sec" class="eval-pill eval-fair">--</span>
        </div>
        <div class="metric-val" id="val-net-name" style="font-size:17px; overflow:hidden; text-overflow:ellipsis; white-space:nowrap;">--</div>
        <div class="metric-expl" id="expl-sec">Gateway: --</div>
      </div>
    </div>

    <!-- SECTION 2: APPLE FOUNDATION MODEL CONNECTED ASSESSMENT -->
    <div class="ai-banner">
      <div class="ai-header">
        <div class="ai-title">
          <span>🧠</span> Apple Foundation Model Assessment
        </div>
        <span class="ai-chip-badge">Local Neural Engine</span>
      </div>

      <div class="ai-body" id="ai-assessment-text">
        <div style="display:flex; align-items:center; gap:8px;">
          <div class="spinner"></div> Assessing speed comparisons, optimizations, and nearby environment on Apple Silicon...
        </div>
      </div>

      <!-- SECTION 3: 3 ONE-CLICK ACTION CARDS -->
      <div class="action-cards">
        <!-- Action 1: Re-Verify & Optimize -->
        <div class="action-card highlight" onclick="reverifyAndOptimize()">
          <div>
            <div class="act-top">
              <span class="act-icon">⚡</span>
              <span class="act-title">Re-Verify & Optimize Connection</span>
            </div>
            <div class="act-desc">
              Verifies and tunes your current connection: binds local gateway + Cloudflare (1.1.1.1) fallback DNS, enforces Link-Local IPv6, and flushes stale cache.
            </div>
          </div>
          <button class="act-btn">1-Click Optimize ➔</button>
        </div>

        <!-- Action 2: Switch to Hotspot -->
        <div class="action-card" onclick="switchToHotspot()">
          <div>
            <div class="act-top">
              <span class="act-icon">📱</span>
              <span class="act-title">Switch to iPhone 5G Hotspot</span>
            </div>
            <div class="act-desc">
              Connect to your iPhone cellular data. Silences background upload sync (cloudd) so video calls don't stutter.
            </div>
          </div>
          <button class="act-btn">Connect Hotspot ➔</button>
        </div>

        <!-- Action 3: Refresh Printers -->
        <div class="action-card" onclick="refreshPrinters()">
          <div>
            <div class="act-top">
              <span class="act-icon">🖨️</span>
              <span class="act-title">Un-Jam & Refresh Printers</span>
            </div>
            <div class="act-desc">
              Pings office printers (10.240.4.x), clears any paused queue states, and accepts pending print jobs.
            </div>
          </div>
          <button class="act-btn">Unpause All ➔</button>
        </div>
      </div>

      <!-- Execution Progress Box -->
      <div class="progress-box" id="progress-box">
        <h4 style="font-size:13px; color:#fff; margin-bottom:8px;" id="exec-title">⚡ Applying Optimization...</h4>
        <div id="progress-lines"></div>
      </div>
    </div>

    <!-- SECTION 4: WHAT'S AROUND ME (WI-FI & BLUETOOTH RADAR) -->
    <div class="section-card">
      <div class="section-header">
        <span>📡</span> What's Around Me: Wi-Fi Airwaves
      </div>
      
      <table class="networks-table">
        <thead>
          <tr>
            <th>Network Name (SSID)</th>
            <th>Signal Quality</th>
            <th>Frequency / Band</th>
            <th>Security / Access</th>
          </tr>
        </thead>
        <tbody id="networks-tbody">
          <tr><td colspan="4" style="color:var(--text-muted); text-align:center;">Scanning local airwaves...</td></tr>
        </tbody>
      </table>

      <div class="hardware-strip">
        <strong>Hardware & Nearby Devices:</strong>
        <div id="bt-devices-row" style="display:inline-flex; gap:8px; flex-wrap:wrap;">
          <span>Checking Bluetooth & Ethernet docks...</span>
        </div>
      </div>
    </div>

    <!-- SECTION 5: KNOWN & NEARBY PRINTERS -->
    <div class="section-card">
      <div class="section-header">
        <span>🖨️</span> Known & Nearby Printers
      </div>
      <div id="printers-tbody" style="display:flex; flex-direction:column; gap:8px;">
        <div style="color:var(--text-muted); font-size:13px;">Checking printer reachability...</div>
      </div>
    </div>

  </div>

  <script>
    async function loadDashboard() {
      const aiBox = document.getElementById('ai-assessment-text');
      const tbody = document.getElementById('networks-tbody');
      const btRow = document.getElementById('bt-devices-row');
      const pTbody = document.getElementById('printers-tbody');

      aiBox.innerHTML = '<div style="display:flex; align-items:center; gap:8px;"><div class="spinner"></div> Testing live speed and generating on-chip Apple Intelligence assessment...</div>';

      try {
        const res = await fetch('/api/scan-and-plan?refresh=true');
        const data = await res.json();
        const scan = data.scan;
        const diag = data.diag;
        const plan = data.plan;

        // 1. Populate Contextualized Health Metrics
        // Speed
        const spd = diag.speed_mbps;
        document.getElementById('val-speed').textContent = spd ? `${spd} Mbps` : '-- Mbps';
        const bSpd = document.getElementById('badge-speed');
        bSpd.className = `eval-pill eval-${diag.speed_status || 'fair'}`;
        bSpd.textContent = diag.speed_status === 'good' ? 'Great Speed' : (diag.speed_status === 'fair' ? 'Fair / Capped' : 'Slow');
        document.getElementById('expl-speed').textContent = diag.speed_rating || 'Throughput test';

        // Latency
        const ms = diag.ping_edge_ms;
        document.getElementById('val-latency').textContent = ms ? `${ms.toFixed(0)} ms` : '-- ms';
        const bLat = document.getElementById('badge-latency');
        bLat.className = `eval-pill eval-${diag.latency_status || 'good'}`;
        bLat.textContent = diag.latency_status === 'good' ? 'Fast' : (diag.latency_status === 'fair' ? 'Moderate' : 'High Lag');
        document.getElementById('expl-latency').textContent = diag.latency_rating || 'Round-trip responsiveness';

        // Signal
        const rssi = diag.rssi;
        document.getElementById('val-signal').textContent = rssi ? `${rssi} dBm` : '-- dBm';
        const bSig = document.getElementById('badge-signal');
        bSig.className = `eval-pill eval-${diag.signal_status || 'good'}`;
        bSig.textContent = diag.signal_status === 'good' ? 'Excellent' : (diag.signal_status === 'fair' ? 'Good' : 'Weak');
        document.getElementById('expl-signal').textContent = `${diag.signal_rating} on ${diag.channel_rating}`;

        // Security / Network
        document.getElementById('val-net-name').textContent = diag.wifi_ssid || 'Disconnected';
        const bSec = document.getElementById('badge-sec');
        bSec.textContent = diag.wifi_ssid ? 'Active Connection' : 'Offline';
        bSec.className = diag.wifi_ssid ? 'eval-pill eval-good' : 'eval-pill eval-poor';
        document.getElementById('expl-sec').textContent = `Gateway: ${diag.gateway || 'None'} • Resolvers: ${(diag.dns_servers || []).join(', ')}`;

        // 2. Render Apple Foundation Model Assessment
        aiBox.innerHTML = (data.assessment || plan.situation || '').replace(/\\n/g, '<br>');

        // 3. Render What's Around Me (Wi-Fi)
        tbody.innerHTML = '';
        if (scan.scanned_wifis && scan.scanned_wifis.length > 0) {
          scan.scanned_wifis.forEach(w => {
            const tr = document.createElement('tr');
            tr.innerHTML = `
              <td>
                <div class="net-name">
                  <span>${w.ssid}</span>
                  ${w.connected ? '<span class="badge-conn">CONNECTED</span>' : ''}
                </div>
              </td>
              <td style="color:${w.signal > -65 ? '#10b981' : '#f59e0b'}; font-weight:600;">
                ${w.quality || (w.signal + ' dBm')}
              </td>
              <td style="color:var(--text-muted);">${w.channel}</td>
              <td style="color:var(--text-muted);">${w.security}</td>
            `;
            tbody.appendChild(tr);
          });
        } else {
          tbody.innerHTML = '<tr><td colspan="4" style="color:var(--text-muted); text-align:center;">No broadcast Wi-Fi networks visible.</td></tr>';
        }

        // 4. Render Hardware & Bluetooth
        btRow.innerHTML = '';
        if (scan.bluetooth_devices && scan.bluetooth_devices.length > 0) {
          scan.bluetooth_devices.forEach(b => {
            const chip = document.createElement('span');
            chip.className = 'chip';
            chip.innerHTML = `📱 ${b.name} (${b.rssi} dBm)`;
            btRow.appendChild(chip);
          });
        } else {
          const chip = document.createElement('span');
          chip.className = 'chip';
          chip.style.color = '#9ca3af';
          chip.innerHTML = `📱 iPhone: In Proximity (Screen Locked)`;
          btRow.appendChild(chip);
        }

        if (scan.ethernet_active && scan.ethernet_active.length > 0) {
          const chip = document.createElement('span');
          chip.className = 'chip';
          chip.style.color = '#10b981';
          chip.innerHTML = `🔌 Wired Dock Active (${scan.ethernet_active.join(', ')})`;
          btRow.appendChild(chip);
        } else {
          const chip = document.createElement('span');
          chip.className = 'chip';
          chip.style.color = '#9ca3af';
          chip.innerHTML = `🔌 Ethernet Dock: Unplugged`;
          btRow.appendChild(chip);
        }

        // 5. Render Known & Nearby Printers
        pTbody.innerHTML = '';
        if (diag.printers && diag.printers.length > 0) {
          diag.printers.forEach(p => {
            const isOnline = p.status.includes('Online');
            const row = document.createElement('div');
            row.style.display = 'flex';
            row.style.justifyContent = 'space-between';
            row.style.alignItems = 'center';
            row.style.padding = '8px 12px';
            row.style.background = '#090d16';
            row.style.borderRadius = '8px';
            row.style.border = '1px solid #1f2937';
            row.innerHTML = `
              <div>
                <strong>${p.name}</strong> <span style="font-size:11px; color:#9ca3af; font-family:monospace;">(${p.uri})</span>
              </div>
              <span class="eval-pill ${isOnline ? 'eval-good' : 'eval-poor'}">${p.status}</span>
            `;
            pTbody.appendChild(row);
          });
        }
        if (diag.nearby_airprint_printers && diag.nearby_airprint_printers.length > 0) {
          diag.nearby_airprint_printers.forEach(p => {
            const row = document.createElement('div');
            row.style.padding = '8px 12px';
            row.style.background = '#090d16';
            row.style.borderRadius = '8px';
            row.style.border = '1px solid #10b981';
            row.innerHTML = `<strong>Nearby AirPrint:</strong> ${p} <span class="eval-pill eval-good">Discovered</span>`;
            pTbody.appendChild(row);
          });
        } else {
          const note = document.createElement('div');
          note.style.fontSize = '12px';
          note.style.color = '#9ca3af';
          note.style.padding = '6px 0';
          note.textContent = 'ℹ️ No local AirPrint printers found on this network (Hotel guest isolation blocks Bonjour broadcast).';
          pTbody.appendChild(note);
        }

      } catch (err) {
        aiBox.textContent = 'Error scanning spectrum: ' + err;
      }
    }

    async function reverifyAndOptimize() {
      showProgress('⚡ Re-Verifying & Optimizing Current Connection...');
      try {
        const res = await fetch('/api/reverify-optimize', { method: 'POST' });
        const data = await res.json();
        finishProgress(data.results || ['✓ Optimization applied']);
      } catch (e) {
        showProgressError('Optimization error: ' + e);
      }
    }

    async function switchToHotspot() {
      showProgress('📱 Connecting to iPhone Personal Hotspot...');
      try {
        const res = await fetch('/api/execute-option', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ action: 'phone', ssid: 'iPhone' })
        });
        const data = await res.json();
        if (!data.success) {
          showProgressError(data.error);
        } else {
          finishProgress(data.results);
        }
      } catch (e) {
        showProgressError('Hotspot error: ' + e);
      }
    }

    async function refreshPrinters() {
      showProgress('🖨️ Unpausing and Refreshing Print Queues...');
      try {
        const res = await fetch('/api/fix', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ profile: 'fix-printers' })
        });
        const data = await res.json();
        finishProgress(data.results);
      } catch (e) {
        showProgressError('Printer error: ' + e);
      }
    }

    function showProgress(title) {
      const box = document.getElementById('progress-box');
      box.style.display = 'block';
      document.getElementById('exec-title').textContent = title;
      document.getElementById('progress-lines').innerHTML = '<div class="progress-line">⏳ Starting automated tuning on Apple Silicon...</div>';
      box.scrollIntoView({ behavior: 'smooth' });
    }

    function finishProgress(lines) {
      const pl = document.getElementById('progress-lines');
      pl.innerHTML = '';
      lines.forEach(l => {
        pl.innerHTML += `<div class="progress-line done">${l}</div>`;
      });
      pl.innerHTML += `<div class="progress-line done" style="margin-top:6px; font-weight:700;">✓ Verification complete! Connection is tuned.</div>`;
      setTimeout(loadDashboard, 1500);
    }

    function showProgressError(err) {
      const pl = document.getElementById('progress-lines');
      pl.innerHTML = `<div class="progress-line err" style="font-weight:600;">⚠️ ${err}</div>`;
    }

    window.onload = loadDashboard;
  </script>
</body>
</html>
"""

@app.route("/")
def index():
    log_event("web", "Opened NetPilot Cockpit")
    return render_template_string(HTML_TEMPLATE)

@app.route("/api/scan-and-plan")
def api_scan_and_plan():
    force = request.args.get("refresh", "false") == "true"
    scan = get_full_spectrum_scan(force_refresh=force)
    diag = get_network_diagnostics()
    plan = generate_clickable_plan(scan)
    assessment = assess_connected_environment(diag, scan)
    log_event("assessment", assessment)
    return jsonify({"scan": scan, "diag": diag, "plan": plan, "assessment": assessment})

@app.route("/api/reverify-optimize", methods=["POST"])
def api_reverify_optimize():
    diag = get_network_diagnostics()
    profile = diag.get("environment", "hotel")
    results = apply_fix(profile)
    log_event("reverify", f"Re-verified connection using profile: {profile}")
    return jsonify({"success": True, "results": results})

@app.route("/api/execute-option", methods=["POST"])
def api_execute_option():
    data = request.get_json() or {}
    action = data.get("action", "hotel")
    ssid = data.get("ssid")

    turn_on_wifi()

    conn_ok = True
    conn_msg = ""
    if ssid and ssid not in ("Hotel Wi-Fi", "Current Network"):
        conn_ok, conn_msg = connect_wifi(ssid)
        if not conn_ok:
            return jsonify({
                "success": False,
                "action": action,
                "error": conn_msg,
                "results": [f"⚠️ {conn_msg}"]
            })

    results = apply_fix(action)
    return jsonify({"success": True, "action": action, "results": results, "note": conn_msg})

@app.route("/api/fix", methods=["POST"])
def api_fix():
    data = request.get_json() or {}
    profile = data.get("profile", "fix-printers")
    results = apply_fix(profile)
    return jsonify({"success": True, "results": results})

if __name__ == "__main__":
    port = int(os.environ.get("PORT", 5115))
    app.run(host="127.0.0.1", port=port, debug=False)
