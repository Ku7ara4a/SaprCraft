import numpy as np
import os
import json

def assemble_system(data):
    """Собирает глобальную матрицу жесткости K и вектор нагрузок P."""
    segments = data.get("segments", [])
    forces = data.get("forces", {})
    point_forces = forces.get("point", [])
    dist_forces = forces.get("distributed", [])

    if not segments:
        raise ValueError("В проекте нет сегментов.")

    n = len(segments) + 1
    K = np.zeros((n, n))
    P = np.zeros(n)

    for i, s in enumerate(segments):
        L = s["length_L"]
        A = s["area"]
        E = s["E"]
        k = (E * A) / L

        K[i, i] += k
        K[i + 1, i + 1] += k
        K[i, i + 1] -= k
        K[i + 1, i] -= k

        q = 0
        for d in dist_forces:
            if d["segment"] == s["id"]:
                q = d["q"]
                break
        if q != 0:
            P[i] += q * L / 2
            P[i + 1] += q * L / 2

    for p in point_forces:
        node_idx = p["node"] - 1
        P[node_idx] += p["F"]

    return K, P, n

def solve_displacements(K, P, supports, n):
    """Решает систему K * u = P с учетом закреплений."""
    fixed_dofs = []
    if supports.get("left", False):
        fixed_dofs.append(0)
    if supports.get("right", False):
        fixed_dofs.append(n - 1)

    if not fixed_dofs:
        raise ValueError("Нет закреплений.")

    free_dofs = [i for i in range(n) if i not in fixed_dofs]

    if len(free_dofs) == 0:
        return np.zeros(n)

    K_free = K[np.ix_(free_dofs, free_dofs)]
    P_free = P[free_dofs]

    try:
        u_free = np.linalg.solve(K_free, P_free)
    except np.linalg.LinAlgError:
        raise ValueError("Матрица вырождена (нет закреплений).")

    u = np.zeros(n)
    for idx, dof in enumerate(free_dofs):
        u[dof] = u_free[idx]

    return u

def calculate_forces(segments, u, dist_forces):
    """Вычисляет внутренние усилия N и напряжения sigma."""
    results = []
    for i, s in enumerate(segments):
        L = s["length_L"]
        A = s["area"]
        E = s["E"]
        k = (E * A) / L

        q = 0
        for d in dist_forces:
            if d["segment"] == s["id"]:
                q = d["q"]
                break

        u_left = u[i]
        u_right = u[i + 1]

        N_left = k * (u_right - u_left) + (q * L) / 2
        N_right = k * (u_right - u_left) - (q * L) / 2

        sigma_left = N_left / A
        sigma_right = N_right / A

        results.append({
            "id": s["id"],
            "L": L,
            "A": A,
            "E": E,
            "q": q,
            "sigma_max": float(s["sigma_max"]) if s.get("sigma_max") is not None else None,
            "N_left": float(N_left),
            "N_right": float(N_right),
            "sigma_left": float(sigma_left),
            "sigma_right": float(sigma_right)
        })

    return results

def calculate_all(data):
    """Главная функция расчёта. Возвращает словарь с результатами."""
    K, P, n = assemble_system(data)
    supports = data.get("supports", {})

    u = solve_displacements(K, P, supports, n)

    dist_forces = data.get("forces", {}).get("distributed", [])
    forces_results = calculate_forces(data["segments"], u, dist_forces)

    return {
        "status": "ok",
        "displacements": [float(x) for x in u],
        "internal_forces": forces_results
    }

def save_to_file(result_dir, project_name, result_data):
    """
    Сохраняет результат в JSON-файл.
    Возвращает кортеж: (успех: bool, имя_файла_или_ошибка: str).
    """
    base_name = os.path.splitext(os.path.basename(project_name))[0]
    if not base_name:
        base_name = "result"

    filename = f"{base_name}_result.json"
    filepath = os.path.join(result_dir, filename)

    try:
        if not os.path.exists(result_dir):
            os.makedirs(result_dir)

        with open(filepath, 'w', encoding='utf-8') as f:
            json.dump(result_data, f, indent=2, ensure_ascii=False)

        return True, filename
    except Exception as e:
        return False, str(e)

def process_and_save(data, result_dir):
    """
    Выполняет расчёт и сразу сохраняет его в файл.
    Возвращает JSON-ответ для сервера.
    """
    project_name = data.get("name", "project")

    result_data = calculate_all(data)

    success, info = save_to_file(result_dir, project_name, result_data)

    if success:
        return {
            "status": "ok",
            "message": f"Success! File {info} saved to 'result' folder."
        }
    else:
        return {
            "status": "error",
            "message": f"Save error: {info}"
        }