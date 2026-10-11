#!/usr/bin/env python3
"""Analiza nagrania z Rejestratora czujników (SensorRecorderService).

Odpowiada na pytanie: KTÓRY czujnik (albo kanał pochodny) najpewniej
odróżnia odjazd ze stacji od wszystkiego innego, co dzieje się na służbie.

Użycie:
    python3 tool/analyze_sensor_recording.py czujniki_20261011_....zip [-o wynik/]

Wejście: plik .zip z aplikacji (przycisk "Udostępnij"), rozpakowany katalog
nagrania albo pojedyncze pliki seg_XXXX.csv.gz.

Wyjście (katalog -o): report.md, ranking.csv, fingerprint.png, overview.png,
departures/NN.png.

Format linii (CSV): t_ms_od_startu,typ,pola...
    s    indeks_czujnika_Androida, wartości...   (lista czujników w nagłówku)
    acc/lin/gyr/mag  x,y,z                       (ścieżka zastępcza, iOS)
    bar  ciśnienie_hPa
    au   rms_dB,peak_dB,low_dB,high_dB,zcr       (poziom dźwięku co 100 ms)
    ble  id,rssi,txPower
    life stan_aplikacji                          (resumed/paused/…)
    m    rodzaj,{json}                           (znaczniki z aplikacji)
Linie zaczynające się od '#' to nagłówek JSON.

"Prawda" = ręczne potwierdzenia odjazdu (m,departure_confirmed z auto=false).
Dla każdego kanału liczymy wynik zmiany s(t) = |średnia(t..t+W) −
średnia(t−G−B..t−G)| / odch.std(t−G−B..t−G) i sprawdzamy, jaki próg łapie 90%
odjazdów i ile fałszywych alarmów na godzinę daje ten próg poza odjazdami.
"""

from __future__ import annotations

import argparse
import gzip
import io
import json
import math
import os
import sys
import zipfile
from collections import defaultdict

import numpy as np
import pandas as pd

BIN_S = 0.1          # siatka analizy: 10 Hz
WIN_AFTER_S = 5.0    # W — okno "po"
WIN_BEFORE_S = 10.0  # B — okno odniesienia "przed"
GAP_S = 1.0          # G — przerwa między oknami
HIT_WINDOW = (-20.0, 5.0)   # gdzie szukać reakcji czujnika względem kliknięcia
EXCLUDE_AROUND_S = 60.0     # strefa wokół odjazdu nieliczona jako fałszywy alarm
REFRACTORY_S = 30.0         # min. odstęp między fałszywymi alarmami
TARGET_RECALL = 0.9

FALLBACK_NAMES = {
    'acc': ('accelerometer', ['x', 'y', 'z']),
    'lin': ('linear_acceleration', ['x', 'y', 'z']),
    'gyr': ('gyroscope', ['x', 'y', 'z']),
    'mag': ('magnetic_field', ['x', 'y', 'z']),
    'bar': ('pressure', ['hPa']),
}
AUDIO_FIELDS = ['rms_db', 'peak_db', 'low_db', 'high_db', 'zcr']
XYZ_TYPES = {'accelerometer', 'linear_acceleration', 'gyroscope', 'magnetic_field', 'gravity',
             'gyroscope_uncalibrated', 'magnetic_field_uncalibrated', 'accelerometer_uncalibrated'}


def fnv1a64_hex(text: str) -> str:
    """Ten sam hash co fnv1a64Hex w sensor_recorder_service.dart."""
    h = 0xcbf29ce484222325
    for b in text.encode('utf-8'):
        h ^= b
        h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return f'{h:016x}'


# ---------------------------------------------------------------- wczytanie

def iter_segment_texts(path: str):
    """(nazwa, tekst) dla każdego segmentu, w kolejności."""
    def decode(name, raw):
        try:
            return gzip.decompress(raw).decode('utf-8', 'replace')
        except (EOFError, OSError):
            # Segment urwany (aplikacja zabita) — odzyskujemy, ile się da.
            d = __import__('zlib').decompressobj(16 + 15)
            return d.decompress(raw).decode('utf-8', 'replace')

    if os.path.isdir(path):
        for name in sorted(os.listdir(path)):
            if name.endswith('.csv.gz'):
                with open(os.path.join(path, name), 'rb') as f:
                    yield name, decode(name, f.read())
    elif path.endswith('.zip'):
        with zipfile.ZipFile(path) as z:
            for name in sorted(z.namelist()):
                if name.endswith('.csv.gz'):
                    yield name, decode(name, z.read(name))
    else:
        with open(path, 'rb') as f:
            yield os.path.basename(path), decode(path, f.read())


def load(paths: list[str]):
    header = None
    rows = defaultdict(list)       # kanał -> [(t, [wartości])]
    marks = []                     # (t, rodzaj, dict)
    life = []                      # (t, stan)
    ble = []                       # (t, id, rssi)
    ble_devices = {}
    for path in paths:
        for _, text in iter_segment_texts(path):
            for line in text.splitlines():
                if not line:
                    continue
                if line.startswith('#'):
                    if header is None:
                        try:
                            header = json.loads(line[1:])
                        except json.JSONDecodeError:
                            pass
                    continue
                parts = line.split(',', 3)
                if len(parts) < 2:
                    continue
                try:
                    t = float(parts[0]) / 1000.0
                except ValueError:
                    continue
                kind = parts[1]
                if kind == 'm':
                    if len(parts) < 4:
                        continue
                    try:
                        data = json.loads(parts[3])
                    except json.JSONDecodeError:
                        data = {}
                    marks.append((t, parts[2], data))
                    if parts[2] == 'ble_device':
                        ble_devices[data.get('id')] = data
                    continue
                fields = line.split(',')[2:]
                if kind == 'life':
                    life.append((t, fields[0] if fields else ''))
                elif kind == 'ble':
                    try:
                        ble.append((t, int(fields[0]), int(fields[1])))
                    except (ValueError, IndexError):
                        pass
                elif kind == 's':
                    try:
                        vals = [float(x) if x else math.nan for x in fields[1:]]
                        rows[('s', int(fields[0]))].append((t, vals))
                    except (ValueError, IndexError):
                        pass
                else:
                    try:
                        rows[(kind, None)].append((t, [float(x) if x else math.nan for x in fields]))
                    except ValueError:
                        pass
    if header is None:
        sys.exit('Nie znaleziono nagłówka — to nie jest nagranie z Rejestratora czujników?')
    return header, rows, marks, life, ble, ble_devices


def channel_names(header, key, n_values):
    kind, idx = key
    if kind == 's':
        sensors = header.get('nativeSensors') or []
        info = next((s for s in sensors if s.get('index') == idx), {})
        base = (info.get('stringType') or f'sensor{idx}').split('.')[-1]
        dup = sum(1 for s in sensors if s.get('stringType') == info.get('stringType')) > 1
        if dup:
            base = f'{base}#{idx}'
        if n_values == 1:
            return base, [base]
        axes = ['x', 'y', 'z'] + [f'v{i}' for i in range(3, n_values)]
        return base, [f'{base}.{a}' for a in axes[:n_values]]
    if kind == 'au':
        return 'audio', [f'audio.{f}' for f in AUDIO_FIELDS[:n_values]]
    base, comps = FALLBACK_NAMES.get(kind, (kind, [f'v{i}' for i in range(n_values)]))
    if n_values == 1:
        return base, [base]
    return base, [f'{base}.{c}' for c in comps[:n_values]]


def build_frame(header, rows, ble):
    """Wspólna siatka 10 Hz, kolumna na każdy kanał (+ pochodne)."""
    series = {}
    bases = {}
    for key, samples in rows.items():
        if not samples:
            continue
        n = max(len(v) for _, v in samples)
        base, names = channel_names(header, key, n)
        t = np.array([s[0] for s in samples])
        vals = np.full((len(samples), n), np.nan)
        for i, (_, v) in enumerate(samples):
            vals[i, :len(v)] = v
        bins = np.floor(t / BIN_S).astype(np.int64)
        df = pd.DataFrame(vals, columns=names)
        df['bin'] = bins
        g = df.groupby('bin').mean()
        for c in names:
            series[c] = g[c]
        bases[base] = names
        if (base.split('#')[0] in XYZ_TYPES) and n >= 3:
            mag = np.sqrt((g[names[:3]] ** 2).sum(axis=1))
            series[f'{base}.|mag|'] = mag

    if ble:
        b = pd.DataFrame(ble, columns=['t', 'id', 'rssi'])
        b['bin'] = np.floor(b['t'] / BIN_S).astype(np.int64)
        lo, hi = b['bin'].min(), b['bin'].max()
        idx = pd.RangeIndex(lo, hi + 1)
        # urządzeń widocznych w ostatnich 5 s
        per_bin = b.groupby('bin')['id'].apply(set).reindex(idx)
        window = int(5 / BIN_S)
        counts = []
        maxr = b.groupby('bin')['rssi'].max().reindex(idx)
        recent = []
        for i, s in enumerate(per_bin):
            recent.append(s if isinstance(s, set) else set())
            if len(recent) > window:
                recent.pop(0)
            counts.append(len(set().union(*recent)))
        series['ble.devices_5s'] = pd.Series(counts, index=idx)
        series['ble.rssi_max'] = maxr.rolling(window, min_periods=1).max()

    frame = pd.DataFrame(series).sort_index()
    frame = frame.reindex(pd.RangeIndex(frame.index.min(), frame.index.max() + 1))
    frame = frame.ffill(limit=int(2 / BIN_S))  # krótkie luki; długie zostają NaN

    # Oś wzdłużna składu: główna składowa przyspieszenia liniowego (telefon
    # zamocowany na stałe → ruch pociągu dominuje w jednym kierunku).
    for base in ('linear_acceleration', 'lin'):
        cols = [f'{base}.{a}' for a in 'xyz']
        if all(c in frame for c in cols):
            m = frame[cols].dropna()
            if len(m) > 100:
                _, _, vt = np.linalg.svd(m.values - m.values.mean(axis=0), full_matrices=False)
                axis = vt[0]
                frame['derived.longitudinal_acc'] = frame[cols].values @ axis
            break
    frame.index = frame.index * BIN_S  # sekundy od startu
    return frame, bases


# ---------------------------------------------------------------- ocena

def change_score(x: pd.Series) -> pd.Series:
    n_after = int(WIN_AFTER_S / BIN_S)
    n_before = int(WIN_BEFORE_S / BIN_S)
    n_gap = int(GAP_S / BIN_S)
    after = x[::-1].rolling(n_after, min_periods=n_after // 2).mean()[::-1]
    before = x.rolling(n_before, min_periods=n_before // 2)
    b_mean = before.mean().shift(n_gap)
    b_std = before.std().shift(n_gap)
    # Dolna granica mianownika: kanały schodkowe (światło, zbliżeniowy,
    # liczba urządzeń BLE) mają na postoju zerowy rozrzut i wynik szedłby w
    # nieskończoność — normalizujemy wtedy względem zmienności całej służby.
    med = np.nanmedian(b_std.values)
    floor = max(0.5 * med if np.isfinite(med) else 0.0, 0.05 * float(np.nanstd(x.values)), 1e-9)
    denom = np.maximum(b_std, floor)
    return (after - b_mean).abs() / denom


def evaluate(frame: pd.DataFrame, truth: np.ndarray):
    results = []
    t = frame.index.values
    total_h = (t[-1] - t[0]) / 3600 if len(t) else 0
    far_mask = np.ones(len(t), dtype=bool)
    for T in truth:
        far_mask &= np.abs(t - T) > EXCLUDE_AROUND_S
    far_hours = far_mask.sum() * BIN_S / 3600
    scores = {}
    for col in frame.columns:
        x = frame[col]
        if x.notna().sum() < 100 or np.nanstd(x.values) == 0:
            continue
        s = change_score(x)
        scores[col] = s
        peaks, onsets = [], []
        for T in truth:
            w = (t >= T + HIT_WINDOW[0]) & (t <= T + HIT_WINDOW[1])
            if not w.any() or np.all(np.isnan(s.values[w])):
                peaks.append(np.nan)
                continue
            peaks.append(np.nanmax(s.values[w]))
        peaks = np.array(peaks)
        valid = peaks[np.isfinite(peaks)]
        if len(valid) < max(2, 0.5 * len(truth)):
            continue
        thr = float(np.quantile(valid, 1 - TARGET_RECALL))
        for T in truth:
            w = np.where((t >= T + HIT_WINDOW[0]) & (t <= T + HIT_WINDOW[1]))[0]
            above = w[s.values[w] >= thr] if len(w) else []
            onsets.append(t[above[0]] - T if len(above) else np.nan)
        # fałszywe alarmy: zbocza narastające ponad próg poza strefami odjazdów
        sv = np.nan_to_num(s.values, nan=0.0)
        above = (sv >= thr) & far_mask
        edges = np.where(above & ~np.roll(above, 1))[0]
        fa, last = 0, -1e9
        for e in edges:
            if t[e] - last >= REFRACTORY_S:
                fa += 1
                last = t[e]
        recall = float(np.mean(valid >= thr)) if len(valid) else 0
        results.append({
            'kanał': col,
            'próg': round(thr, 2),
            'wykryte_odjazdy': f'{int(np.sum(valid >= thr))}/{len(truth)}',
            'fałszywe_alarmy_na_h': round(fa / far_hours, 1) if far_hours > 0 else math.nan,
            'mediana_wyprzedzenia_s': round(float(np.nanmedian(onsets)), 1) if np.isfinite(np.nanmedian(onsets)) else math.nan,
            'mediana_szczytu': round(float(np.median(valid)), 1),
            'recall': recall,
        })
    ranking = pd.DataFrame(results)
    if not ranking.empty:
        ranking = ranking.sort_values(['fałszywe_alarmy_na_h', 'mediana_szczytu'], ascending=[True, False])
    return ranking, scores, total_h


# ---------------------------------------------------------------- wykresy

def plots(frame, ranking, truth, marks, out):
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt

    top = list(ranking['kanał'].head(8)) if not ranking.empty else list(frame.columns[:8])
    t = frame.index.values

    # Odcisk odjazdu: średni przebieg (z-score) wokół kliknięcia
    if len(truth):
        fig, axes = plt.subplots(len(top), 1, figsize=(10, 1.8 * len(top)), sharex=True, squeeze=False)
        rel = np.arange(-60, 60 + BIN_S / 2, BIN_S)
        for ax, col in zip(axes[:, 0], top):
            x = frame[col]
            mu, sd = np.nanmean(x.values), np.nanstd(x.values) or 1
            stack = []
            for T in truth:
                stack.append(np.interp(T + rel, t, (x.values - mu) / sd, left=np.nan, right=np.nan))
            stack = np.array(stack)
            med = np.nanmedian(stack, axis=0)
            q1, q3 = np.nanpercentile(stack, 25, axis=0), np.nanpercentile(stack, 75, axis=0)
            ax.fill_between(rel, q1, q3, alpha=0.25)
            ax.plot(rel, med, lw=1.2)
            ax.axvline(0, color='k', lw=0.8, ls='--')
            ax.set_ylabel(col, rotation=0, ha='right', fontsize=8)
        axes[-1, 0].set_xlabel('sekundy względem ręcznego potwierdzenia odjazdu')
        fig.suptitle(f'Odcisk odjazdu — mediana i IQR z {len(truth)} odjazdów (z-score)')
        fig.tight_layout()
        fig.savefig(os.path.join(out, 'fingerprint.png'), dpi=110)
        plt.close(fig)

    # Przegląd całej służby
    pick = [c for c in ['derived.longitudinal_acc', 'linear_acceleration.|mag|', 'lin.|mag|', 'pressure',
                        'light', 'proximity', 'audio.rms_db', 'ble.devices_5s', 'magnetic_field.|mag|']
            if c in frame][:7]
    if pick:
        fig, axes = plt.subplots(len(pick), 1, figsize=(16, 1.6 * len(pick)), sharex=True, squeeze=False)
        for ax, col in zip(axes[:, 0], pick):
            x = frame[col].rolling(int(1 / BIN_S), min_periods=1).mean()
            ax.plot(t / 60, x.values, lw=0.5)
            for T in truth:
                ax.axvline(T / 60, color='g', lw=0.5, alpha=0.6)
            for (tm, kind, _) in marks:
                if kind == 'auto_detector_fired':
                    ax.axvline(tm / 60, color='r', lw=0.5, alpha=0.6, ls=':')
            ax.set_ylabel(col, rotation=0, ha='right', fontsize=8)
        axes[-1, 0].set_xlabel('minuty od startu nagrania (zielone = ręczny odjazd, czerwone kropki = auto-wykrycie)')
        fig.tight_layout()
        fig.savefig(os.path.join(out, 'overview.png'), dpi=100)
        plt.close(fig)

    # Każdy odjazd osobno
    dep_dir = os.path.join(out, 'departures')
    os.makedirs(dep_dir, exist_ok=True)
    station_by_t = {tm: d.get('stationName') or d.get('stationCode') for tm, k, d in marks if k == 'departure_confirmed'}
    for i, T in enumerate(truth, 1):
        w = (t >= T - 60) & (t <= T + 60)
        if not w.any():
            continue
        cols = top[:6]
        fig, axes = plt.subplots(len(cols), 1, figsize=(9, 1.5 * len(cols)), sharex=True, squeeze=False)
        for ax, col in zip(axes[:, 0], cols):
            ax.plot(t[w] - T, frame[col].values[w], lw=0.7)
            ax.axvline(0, color='k', lw=0.8, ls='--')
            ax.set_ylabel(col, rotation=0, ha='right', fontsize=7)
        fig.suptitle(f'Odjazd {i}: {station_by_t.get(T, "")}')
        fig.tight_layout()
        fig.savefig(os.path.join(dep_dir, f'{i:02d}.png'), dpi=90)
        plt.close(fig)


# ---------------------------------------------------------------- raport

def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('inputs', nargs='+')
    ap.add_argument('-o', '--out', default='analiza_czujnikow')
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    header, rows, marks, life, ble, ble_devices = load(args.inputs)
    frame, bases = build_frame(header, rows, ble)
    confirmations = [(t, d) for t, k, d in marks if k == 'departure_confirmed']
    truth = np.array(sorted(t for t, d in confirmations if not d.get('auto')))
    autos = [(t, d) for t, d in confirmations if d.get('auto')]
    ranking, _, total_h = evaluate(frame, truth)
    ranking.to_csv(os.path.join(args.out, 'ranking.csv'), index=False)
    plots(frame, ranking, truth, marks, args.out)

    meta = header.get('meta', {})
    lines = [
        f"# Analiza nagrania {header.get('recordingId')}",
        '',
        f"- Linia: {meta.get('line')}, pociąg: {meta.get('trainNumber')} ({meta.get('trainModelGroup') or 'model nieznany'})",
        f"- Czas nagrania: {total_h:.2f} h, platforma: {header.get('platform')} {header.get('osVersion')}",
        f"- Czujniki/kanały: {len(frame.columns)} ({', '.join(sorted(bases))})",
        f"- Odjazdy potwierdzone ręcznie: {len(truth)}, automatycznie: {len(autos)}",
        f"- Nadajniki Bluetooth: {len(ble_devices)}",
    ]
    paused = [t for t, s in life if s in ('paused', 'hidden')]
    if paused:
        lines.append(f'- Aplikacja w tle {len(paused)}× — w tych miejscach dane mogą mieć luki')
    lines += ['', '## Ranking kanałów', '',
              f'Próg dobrany tak, by łapać {int(TARGET_RECALL * 100)}% ręcznych odjazdów w oknie '
              f'{HIT_WINDOW[0]:.0f}…+{HIT_WINDOW[1]:.0f} s wokół kliknięcia. Mniej fałszywych '
              'alarmów na godzinę = lepszy kanał. Ujemne wyprzedzenie = czujnik reaguje PRZED kliknięciem.', '']
    if ranking.empty:
        lines.append('_Za mało ręcznych potwierdzeń odjazdu, żeby ocenić kanały._')
    else:
        cols = ['kanał', 'wykryte_odjazdy', 'fałszywe_alarmy_na_h', 'mediana_wyprzedzenia_s', 'mediana_szczytu', 'próg']
        top = ranking[cols].head(20)
        lines.append('| ' + ' | '.join(cols) + ' |')
        lines.append('|' + '---|' * len(cols))
        for _, r in top.iterrows():
            lines.append('| ' + ' | '.join(str(r[c]) for c in cols) + ' |')
    lines += ['', '![odcisk odjazdu](fingerprint.png)', '', '![przegląd](overview.png)', '']
    with open(os.path.join(args.out, 'report.md'), 'w', encoding='utf-8') as f:
        f.write('\n'.join(lines))
    print('\n'.join(lines[:8]))
    print(f'\nRaport: {os.path.join(args.out, "report.md")}')


if __name__ == '__main__':
    main()
