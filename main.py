import threading
import time
import subprocess
import sys
import os
import glob
import shutil
import re
import psutil
import json
import numpy as np
import io
import base64
from flask import Flask, request, jsonify

import solver

# ---------- графики ----------
try:
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
except Exception:
    plt = None

# НАСТРОЙКИ
INSTANCE_NAME = "SaprCraft"
SERVER_HOST = "127.0.0.1"
SERVER_PORT = 8080

if getattr(sys, 'frozen', False):
    GLOBAL_PATH = os.path.dirname(sys.executable)
else:
    GLOBAL_PATH = os.path.dirname(os.path.abspath(__file__))

def find_prism_launcher():
    local_appdata = os.getenv('LOCALAPPDATA')
    if local_appdata:
        p = os.path.join(local_appdata, "Programs", "PrismLauncher", "prismlauncher.exe")
        if os.path.exists(p):
            return p
    program_files = os.getenv('ProgramFiles')
    if program_files:
        p = os.path.join(program_files, "PrismLauncher", "prismlauncher.exe")
        if os.path.exists(p):
            return p
    program_files_x86 = os.getenv('ProgramFiles(x86)')
    if program_files_x86:
        p = os.path.join(program_files_x86, "PrismLauncher", "prismlauncher.exe")
        if os.path.exists(p):
            return p
    return None

# JSON-результаты для ComputerCraft (их читает plot_results.lua)
RESULT_DIR = os.path.join(
    GLOBAL_PATH, "minecraft", "saves", "New World",
    "computercraft", "computer", "4", "data", "result"
)

# Папка для HTML-отчётов, скриншотов и графиков — рядом с .exe
REPORT_DIR = os.path.join(GLOBAL_PATH, "reports")
os.makedirs(REPORT_DIR, exist_ok=True)
print("REPORT_DIR =", REPORT_DIR)

# Шаг по длине стержня для таблицы N(x), U(x), σ(x) в отчёте.
# Можно переопределить для конкретного запроса полем "step" в POST /screenshot.
TABLE_STEP = 0.5

# Сколько точек на стержень для гладкой кривой U(x) на графике
CURVE_POINTS = 40

CAMPFIRE_OUT_DIR = os.path.join(GLOBAL_PATH, "director")
SCREENSHOTS_DIR = os.path.join(GLOBAL_PATH, "minecraft", "screenshots")
MCP_CMD = ["campfire-director-mcp"]

PRISM_PATH = find_prism_launcher()
if not PRISM_PATH:
    print("[WARN] Prism Launcher не найден. Укажите путь вручную.")
    PRISM_PATH = r"C:\Program Files\PrismLauncher\prismlauncher.exe"


# ---------- MCP (Campfire Director) ----------
class MCPClient:
    def __init__(self):
        self.proc = None
        self.req_id = 0
        self._call_lock = threading.Lock()

    def start(self):
        if self.proc and self.proc.poll() is None:
            return True
        try:
            env = dict(os.environ)
            env["MC_GAME_DIR"] = os.path.join(GLOBAL_PATH, "minecraft")
            self.proc = subprocess.Popen(
                MCP_CMD,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                env=env,
            )
            self._call("initialize", {
                "protocolVersion": "2024-11-05",
                "capabilities": {},
                "clientInfo": {"name": "sapr-report", "version": "1.0"}
            })
            return True
        except FileNotFoundError:
            print("[MCP] campfire-director-mcp not found in PATH")
            return False
        except Exception as e:
            print(f"[MCP] start error: {e}")
            return False

    def _call(self, method, params=None):
        if not self.proc:
            return None
        self.req_id += 1
        msg = {"jsonrpc": "2.0", "id": self.req_id, "method": method, "params": params or {}}
        try:
            self.proc.stdin.write(json.dumps(msg) + "\n")
            self.proc.stdin.flush()
            line = self.proc.stdout.readline()
            if not line:
                return None
            return json.loads(line)
        except Exception as e:
            print(f"[MCP] call error ({method}): {e}")
            return None

    def list_tools(self):
        return self._call("tools/list", {})

    def call_tool(self, name, arguments=None):
        return self._call("tools/call", {"name": name, "arguments": arguments or {}})

    def stop(self):
        if self.proc and self.proc.poll() is None:
            try:
                self.proc.terminate()
                self.proc.wait(timeout=3)
            except Exception:
                self.proc.kill()
        self.proc = None

mcp = MCPClient()

def camera_distance_for_length(total_L):
    if total_L <= 5:
        return 150
    elif total_L <= 10:
        return 200
    else:
        return 250.0

def compute_camera_distance_from_result(result_path):
    try:
        with open(result_path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        return 212.0
    forces = data.get("internal_forces", [])
    total_L = sum(seg.get("L", 0) for seg in forces)
    return camera_distance_for_length(total_L)

def take_campfire_screenshot(dist=None):
    if not mcp.start():
        return False, "MCP server not started"

    mcp.call_tool("clean_view", {"hide_hud": True, "hide_chat": True})

    if dist is None:
        result_files = glob.glob(os.path.join(RESULT_DIR, "*_result.json"))
        dist = 212.0
        if result_files:
            latest = max(result_files, key=os.path.getmtime)
            dist = compute_camera_distance_from_result(latest)

    CENTER_X, CENTER_Y, CENTER_Z = 0, 280, 0

    res = mcp.call_tool("camera_fixed", {
        "x": float(CENTER_X),
        "y": float(CENTER_Y + 2),
        "z": float(CENTER_Z + dist),
        "yaw": 180.0,
        "pitch": 0.0
    })
    if res and res.get("result", {}).get("isError"):
        return False, "camera_fixed failed: " + json.dumps(res)[:300]

    time.sleep(max(2.0, min(6.0, dist / 100.0)))

    res = mcp.call_tool("screenshot", {"name": "report"})
    if not res or res.get("result", {}).get("isError"):
        return False, "screenshot failed: " + json.dumps(res)[:300]

    mcp.call_tool("camera_off", {})
    mcp.call_tool("clean_view", {"hide_hud": False, "hide_chat": False})

    return True, f"screenshot done, dist={dist:.1f}"

def safe_base(project_name):
    """Имя проекта без расширения и без символов, недопустимых в путях Windows."""
    base = os.path.splitext(os.path.basename(str(project_name)))[0]
    base = re.sub(r'[<>:"/\\|?*\x00-\x1f]', "_", base).strip(" .")
    return base or "project"

def project_dir_for(project_name):
    """Отдельная папка отчёта для проекта: reports/<имя проекта>/"""
    path = os.path.join(REPORT_DIR, safe_base(project_name))
    os.makedirs(path, exist_ok=True)
    return path

def copy_latest_screenshot(dst_dir):
    """Копирует самый свежий PNG из screenshots/ или director/ в папку проекта."""
    latest_path = None
    latest_mtime = -1.0

    for directory in (SCREENSHOTS_DIR, CAMPFIRE_OUT_DIR):
        try:
            with os.scandir(directory) as entries:
                for entry in entries:
                    if not entry.is_file() or not entry.name.lower().endswith(".png"):
                        continue
                    try:
                        mtime = entry.stat().st_mtime
                    except OSError:
                        continue
                    if mtime > latest_mtime:
                        latest_path = entry.path
                        latest_mtime = mtime
        except OSError:
            continue

    if latest_path is None:
        return False, "no PNG files in screenshots/director"

    os.makedirs(dst_dir, exist_ok=True)
    dst = os.path.join(dst_dir, "report_screenshot.png")
    shutil.copy2(latest_path, dst)
    return True, dst


# ---------- ГРАФИКИ И ОТЧЁТ ----------
EPS_OVER = 1e-5
EPS_NEAR = 1e-3

def stress_status(seg):
    smax = seg.get("sigma_max")
    if smax is None or smax <= 0:
        return "ok"
    vals = [seg.get("sigma_left", 0.0), seg.get("sigma_right", 0.0)]
    abs_max = max(abs(v) for v in vals)
    if abs_max > smax + EPS_OVER:
        return "over"
    elif abs_max >= smax - EPS_NEAR:
        return "near"
    return "ok"

def load_result_by_project(project_name):
    base = os.path.splitext(os.path.basename(project_name))[0]
    path = os.path.join(RESULT_DIR, f"{base}_result.json")
    if not os.path.exists(path):
        return None, f"result not found: {path}"
    try:
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f), None
    except Exception as e:
        return None, str(e)

def build_series(result_data, comp):
    forces = result_data.get("internal_forces", [])
    disps = result_data.get("displacements", [])
    xs, ys = [], []
    x0 = 0.0
    for i, seg in enumerate(forces):
        L = seg.get("L", 0.0)
        if comp == "N":
            yL, yR = seg.get("N_left", 0.0), seg.get("N_right", 0.0)
        elif comp == "U":
            u_l = disps[i] if i < len(disps) else 0.0
            u_r = disps[i + 1] if i + 1 < len(disps) else 0.0
            # U(x) — парабола при распределённой нагрузке: берём много точек
            if L > 0:
                prof = rod_profile(seg, u_l, u_r, L / CURVE_POINTS)
                xs.extend(x0 + p[0] for p in prof)
                ys.extend(p[2] for p in prof)
            else:
                xs.extend([x0, x0])
                ys.extend([u_l, u_r])
            x0 += L
            continue
        else:
            yL, yR = seg.get("sigma_left", 0.0), seg.get("sigma_right", 0.0)
        xs.extend([x0, x0 + L])
        ys.extend([yL, yR])
        x0 += L
    return xs, ys

def frange_points(L, step):
    """Точки x = 0, step, 2*step, ... и обязательно конец стержня L."""
    if L <= 0 or step <= 0:
        return [0.0]
    n = int(L / step + 1e-9)
    pts = [i * step for i in range(n + 1)]
    if L - pts[-1] > 1e-9:
        pts.append(L)
    else:
        pts[-1] = L
    return pts

def rod_profile(seg, u_left, u_right, step):
    """Значения N(x), U(x), σ(x) на стержне с заданным шагом.
    N и σ линейны по длине. U — интеграл N/(EA) (парабола при распределённой
    нагрузке), привязанный к узловым перемещениям u_left и u_right."""
    L = seg.get("L", 0.0)
    NL, NR = seg.get("N_left", 0.0), seg.get("N_right", 0.0)
    sL, sR = seg.get("sigma_left", 0.0), seg.get("sigma_right", 0.0)
    EA = seg.get("E", 0.0) * seg.get("A", 0.0)
    pts = frange_points(L, step)

    def shape(x):  # ∫0..x N dx
        return NL * x + (NR - NL) * x * x / (2.0 * L) if L > 0 else 0.0

    total = shape(L) if L > 0 else 0.0
    du = u_right - u_left
    tol = 1e-6 * max(1.0, abs(u_left), abs(u_right))
    if L > 0 and EA and abs(total / EA - du) <= tol:
        k = 1.0 / EA                      # E и A согласованы с расчётом
    elif L > 0 and abs(total) > 1e-12:
        k = du / total                    # масштаб по узловым перемещениям
    else:
        k = None                          # интерполируем линейно

    rows = []
    for x in pts:
        t = x / L if L > 0 else 0.0
        N = NL + (NR - NL) * t
        S = sL + (sR - sL) * t
        U = u_left + k * shape(x) if k is not None else u_left + du * t
        rows.append((x, N, U, S))
    return rows

def build_profiles_html(result_data, step):
    forces = result_data.get("internal_forces", [])
    disps = result_data.get("displacements", [])
    blocks = []
    x0 = 0.0
    for i, seg in enumerate(forces):
        u_l = disps[i] if i < len(disps) else 0.0
        u_r = disps[i + 1] if i + 1 < len(disps) else 0.0
        rows = rod_profile(seg, u_l, u_r, step)
        body = "\n".join(
            f"<tr><td>{x:.3f}</td><td>{x0 + x:.3f}</td>"
            f"<td>{N:.4f}</td><td>{U:.6f}</td><td>{S:.4f}</td></tr>"
            for x, N, U, S in rows
        )
        blocks.append(
            f"<h3>Стержень {seg.get('id', i + 1)} (L = {seg.get('L', 0):.3f})</h3>\n"
            "<table>\n<tr><th>x (на стержне)</th><th>x (общая)</th>"
            "<th>N(x)</th><th>U(x)</th><th>σ(x)</th></tr>\n"
            f"{body}\n</table>"
        )
        x0 += seg.get("L", 0.0)
    return "\n".join(blocks)

_PLOT_LOCK = threading.Lock()


def render_graph_png(result_data, comp, title, out_path):
    if plt is None:
        return False, "matplotlib not installed"

    xs, ys = build_series(result_data, comp)
    if not xs:
        return False, "no data"

    # Переводим в numpy-массивы, чтобы работали сравнения y >= 0
    x_arr = np.asarray(xs, dtype=float)
    y_arr = np.asarray(ys, dtype=float)

    with _PLOT_LOCK:
        fig, ax = plt.subplots(figsize=(10, 4), dpi=120)
        try:
            # Ось нуля для наглядности
            ax.axhline(0, color="gray", linewidth=1, alpha=0.6)

            # Основной график
            ax.plot(x_arr, y_arr, color="#6ab04c", linewidth=2)

            # Штриховка выше нуля (в тон основной линии)
            ax.fill_between(
                x_arr, y_arr, 0,
                where=(y_arr >= 0),
                interpolate=True,
                facecolor="none",
                edgecolor="#6ab04c",
                hatch="///",
                linewidth=0.0,
                alpha=0.7
            )

            # Штриховка ниже нуля (например, контрастным красным/оранжевым)
            ax.fill_between(
                x_arr, y_arr, 0,
                where=(y_arr < 0),
                interpolate=True,
                facecolor="none",
                edgecolor="#eb4d4b",
                hatch="\\\\\\",
                linewidth=0.0,
                alpha=0.7
            )

            ax.set_title(title)
            ax.set_xlabel("x (L)")
            ax.set_ylabel(comp)
            ax.grid(True, alpha=0.3)
            fig.tight_layout()
            fig.savefig(out_path)
        finally:
            plt.close(fig)

    return True, out_path

def build_report_html(project_name, result_data, screenshot_path, step=None):
    out_dir = project_dir_for(project_name)
    base = safe_base(project_name)
    out_html = os.path.join(out_dir, f"report_{base}.html")
    if not isinstance(step, (int, float)) or step <= 0:
        step = TABLE_STEP

    graphs = []
    for comp, title in (("N", "N(x)"), ("U", "U(x)"), ("S", "σ(x)")):
        gpath = os.path.join(out_dir, f"report_{base}_{comp}.png")
        ok, _ = render_graph_png(result_data, comp, title, gpath)
        if ok:
            graphs.append((title, f"report_{base}_{comp}.png"))

    forces = result_data.get("internal_forces", [])
    over_count = 0
    near_count = 0
    rows_html = []
    for seg in forces:
        st = stress_status(seg)
        if st == "over":
            over_count += 1
            row_bg = "#3a0f0f"
        elif st == "near":
            near_count += 1
            row_bg = "#3a350f"
        else:
            row_bg = ""
        smax = seg.get("sigma_max")
        smax_str = f"{smax:.4f}" if isinstance(smax, (int, float)) else "—"
        rows_html.append(
            f'<tr style="background:{row_bg}">'
            f"<td>{seg.get('id','')}</td>"
            f"<td>{seg.get('L',0):.3f}</td>"
            f"<td>{seg.get('A',0):.3f}</td>"
            f"<td>{seg.get('E',0):.3f}</td>"
            f"<td>{smax_str}</td>"
            f"<td>{seg.get('N_left',0):.3f}</td>"
            f"<td>{seg.get('N_right',0):.3f}</td>"
            f"<td>{seg.get('sigma_left',0):.4f}</td>"
            f"<td>{seg.get('sigma_right',0):.4f}</td>"
            f"<td>{st}</td>"
            f"</tr>"
        )
    table_html = "\n".join(rows_html)

    total = len(forces)
    summary_html = (
        f"<p><b>Всего стержней:</b> {total}. "
        f"<b>Превышение допускаемого напряжения:</b> "
        f"<span style='color:#ff6b6b'>{over_count}</span>. "
        f"<b>Близко к пределу:</b> "
        f"<span style='color:#f1c40f'>{near_count}</span>.</p>"
    )

    graphs_html = "\n".join(
        f'<h3>{t}</h3><img src="{src}" style="max-width:100%;border:1px solid #444;"/>'
        for t, src in graphs
    )

    profiles_html = build_profiles_html(result_data, step)

    screenshot_html = ""
    if screenshot_path and os.path.exists(screenshot_path):
        screenshot_html = (
            '<h2>Визуализация конструкции (Minecraft)</h2>'
            f'<img src="{os.path.basename(screenshot_path)}" style="max-width:100%;border:1px solid #444;"/>'
        )

    html = f"""<!DOCTYPE html>
<html lang="ru">
<head>
<meta charset="utf-8"/>
<title>Отчёт — {base}</title>
<style>
  body {{ background:#111; color:#eee; font-family: Consolas, monospace; padding:20px; }}
  table {{ border-collapse: collapse; margin: 10px 0; }}
  th, td {{ border:1px solid #444; padding:4px 8px; text-align:right; }}
  th {{ background:#222; }}
  h1, h2, h3 {{ color:#f1c40f; }}
</style>
</head>
<body>
<h1>Отчёт по проекту: {base}</h1>
{summary_html}
{screenshot_html}
<h2>Таблица по стержням</h2>
<table>
<tr>
  <th>id</th><th>L</th><th>A</th><th>E</th><th>σ_max</th>
  <th>N_left</th><th>N_right</th><th>σ_left</th><th>σ_right</th><th>status</th>
</tr>
{table_html}
</table>
<h2>Графики</h2>
{graphs_html}
<h2>Значения N(x), U(x), σ(x) по стержням (шаг {step:g})</h2>
{profiles_html}
</body>
</html>"""

    with open(out_html, "w", encoding="utf-8") as f:
        f.write(html)
    return out_html


# ---------- Flask ----------
app = Flask(__name__)

@app.route('/calculate', methods=['POST'])
def calculate():
    data = request.get_json(silent=True)
    if not isinstance(data, dict):
        return jsonify({"error": "No data received"}), 400
    try:
        response = solver.process_and_save(data, RESULT_DIR)
        code = 200 if response["status"] == "ok" else 500
        return jsonify(response), code
    except ValueError as e:
        return jsonify({"status": "error", "message": str(e)}), 400
    except Exception as e:
        print(f"[ERROR] Ошибка при расчете: {e}")
        return jsonify({"status": "error", "message": str(e)}), 500

@app.route('/screenshot', methods=['POST'])
def screenshot_endpoint():
    payload = request.get_json(silent=True) or {}
    project = payload.get("project") or "project"
    dist = payload.get("dist")
    step = payload.get("step")
    project_dir = project_dir_for(project)

    print(f"[REPORT] Screenshot for project: {project}, dist={dist}")
    ok, msg = take_campfire_screenshot(dist)
    print(f"[REPORT] MCP response: {msg}")
    if not ok:
        return jsonify({"ok": False, "message": msg}), 500

    screenshot_path = None
    for _ in range(20):
        sok, spath = copy_latest_screenshot(project_dir)
        if sok:
            screenshot_path = spath
            break
        time.sleep(0.5)

    result_data, err = load_result_by_project(project)
    if err:
        return jsonify({"ok": False, "message": err}), 500

    try:
        report_path = build_report_html(project, result_data, screenshot_path, step)
    except Exception as e:
        return jsonify({"ok": False, "message": f"report error: {e}"}), 500

    return jsonify({
        "ok": True,
        "message": "screenshot + report done",
        "screenshot": screenshot_path,
        "report": report_path,
    }), 200

@app.route('/mcp_tools', methods=['GET'])
def mcp_tools():
    if not mcp.start():
        return jsonify({"ok": False, "message": "MCP server not started"}), 500
    res = mcp.list_tools()
    return jsonify({"ok": True, "tools": res}), 200

def run_server():
    print(f"[SERVER] Starting on http://{SERVER_HOST}:{SERVER_PORT} ...")
    app.run(host=SERVER_HOST, port=SERVER_PORT, debug=False, use_reloader=False)


# ---------- Prism ----------
def launch_prism():
    print(f"[PRISM] Launching instance: {INSTANCE_NAME}")
    old_pids = {p.pid for p in psutil.process_iter()}
    try:
        subprocess.Popen([PRISM_PATH, "--launch", INSTANCE_NAME])
    except FileNotFoundError:
        print(f"[ERROR] Prism not found at: {PRISM_PATH}")
        return False

    print("[PRISM] Waiting for Minecraft process to start...")
    game_process = None
    for _ in range(60):
        time.sleep(1)
        for proc in psutil.process_iter(['name']):
            if proc.pid not in old_pids and proc.info['name'] and 'javaw' in proc.info['name'].lower():
                game_process = proc
                break
        if game_process:
            break

    if not game_process:
        print("[ERROR] Minecraft process not found.")
        return False

    print(f"[PRISM] Minecraft is running (PID: {game_process.pid}). Waiting...")
    game_process.wait()
    print("[PRISM] Minecraft closed.")
    return True


if __name__ == '__main__':
    server_thread = threading.Thread(target=run_server, daemon=True)
    server_thread.start()
    time.sleep(1)

    if not launch_prism():
        print("[MAIN] Сервер продолжает работать, Ctrl+C для выхода.")
        try:
            while server_thread.is_alive():
                time.sleep(1)
        except KeyboardInterrupt:
            pass

    mcp.stop()
    print("[MAIN] All processes finished.")