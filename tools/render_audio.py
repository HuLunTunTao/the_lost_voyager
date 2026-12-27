"""Render original game audio with NumPy, SciPy and ffmpeg (libvorbis)."""
import subprocess
from pathlib import Path
import numpy as np
from scipy.signal import butter, sosfilt

ROOT = Path(__file__).resolve().parents[1] / 'resource/sound'
SR = 44100
rng = np.random.default_rng(61227)
tau = 2*np.pi


def export(name, x):
    path = ROOT / (name + '.ogg')
    path.parent.mkdir(exist_ok=True, parents=True)
    # Vorbis reconstruction can overshoot on noisy transients.
    x = x / abs(x).max() * (.59 if name.startswith(('explosion/', 'weapon/', 'impact/')) else .79)
    subprocess.run(['ffmpeg', '-loglevel', 'error', '-y', '-f', 'f32le', '-ar', str(SR),
                    '-ac', str(x.shape[1] if x.ndim == 2 else 1), '-i', '-',
                    '-c:a', 'libvorbis', '-q:a', '5', str(path)], input=x.astype('<f4').tobytes(), check=True)


def noise(t, low, high):
    y = sosfilt(butter(2, [low, high], fs=SR, btype='band', output='sos'), rng.standard_normal(t.size))
    return y / y.std()


def gates():
    # Periodic partials and a circularly filtered noise bed keep the field seamless.
    t = np.arange(8*SR)/SR
    phase = tau*t
    local = np.random.default_rng(745)
    freq = np.fft.rfftfreq(t.size, 1/SR)
    haze = np.fft.irfft(np.fft.rfft(local.normal(size=t.size))*np.exp(-((freq-280)/166)**2))
    field = (.47*np.sin(phase*62 + .44*np.sin(phase*.375))
             + .29*np.sin(phase*93.125 + .72*np.sin(phase*.5))
             + .13*np.sin(phase*186.5) + .065*np.sin(phase*434.25 + np.sin(phase*.75)))
    export('gate/field', field*(.78+.14*np.cos(.625*phase))+.105*haze/haze.std())

    for key, duration, lo, hi in [('open', .78, 76, 385), ('close', .83, 276, 50),
                                  ('transit', 1.38, 45, 980), ('arrival', 1.86, 396, 64)]:
        t = np.arange(round(duration*SR))/SR
        u = t/duration
        peak = {'open': .51, 'close': .29, 'transit': .6, 'arrival': .09}[key]
        sweep = lo+(hi-lo)*np.minimum(1, u/(peak+.1))**1.7
        p = tau*np.cumsum(sweep)/SR
        air = sosfilt(butter(2, [95, 3150], btype='band', fs=SR, output='sos'), local.normal(size=t.size))
        width = np.where(u < peak, peak*.59, (1-peak)*.45)
        envelope = np.exp(-((u-peak)/width)**2)*np.minimum(1,t/.039)*np.minimum(1,(duration-t)/.12)
        body = .39*np.sin(p+.5*np.sin(2.015*p))+.17*np.sin(1.497*p)+air*.88
        hit = np.maximum(0, t-peak*duration)
        shock = np.sin(tau*(55*hit+2.8*(1-np.exp(-34*hit))))*np.exp(-hit*6)
        if key == 'transit':
            body = body*.54 + air*1.12 + .37*np.sin(p*.27)
        if key == 'arrival':
            body += .21*np.sin(tau*186*t)+.1*np.sin(tau*372.4*t)
        export('gate/'+key, .78*np.tanh(body*envelope + .63*shock*np.minimum(1,(duration-t)/.08)))

    t = np.arange(round(.56*SR))/SR
    cue = np.zeros_like(t)
    for delay, hz in [(0, 558), (.092, 837)]:
        u = np.maximum(t-delay, 0)
        cue += np.sin(tau*hz*u+.25*np.sin(tau*hz*2*u))*np.exp(-10*u)*np.minimum(1,u/.009)
    export('gate/ready', cue*np.minimum(1,(.56-t)/.05))


def engines():
    t = np.arange(9*SR)/SR
    # Fold the last second into the first with a constant-power crossfade.
    for name, high in [('thrust', 2100), ('distant', 380)]:
        y = noise(t, 48, 180)*.38 + noise(t, 190, high)*.19
        y += .22*np.sin(tau*73*t + .85*np.sin(tau*1.35*t))
        if name == 'thrust':
            y += .085*np.sin(tau*326*t + 2*np.sin(tau*.72*t)) + .045*noise(t, 2500, 6200)
        a = np.linspace(0, np.pi/2, SR)
        y[:SR] = y[-SR:]*np.cos(a) + y[:SR]*np.sin(a)
        export('engine/'+name, np.tanh(y[:-SR]))


def effects():
    # duration, sweep start/end, noise band ceiling, noise amount, decay
    specs = {
        'ui/tick': (.053, 920, 1150, 5000, .02, 6), 'ui/click': (.11, 670, 1040, 4200, .06, 5),
        'ui/back': (.16, 680, 335, 3100, .03, 4), 'ui/error': (.22, 214, 149, 900, .12, 3),
        'ui/reward': (.43, 640, 1500, 3300, .01, 3),
        'engine/start': (.32, 66, 324, 1900, .75, 4), 'engine/stop': (.49, 294, 58, 950, .45, 4),
        'engine/pass': (.77, 460, 81, 2600, .94, 2),
        'weapon/cannon': (.26, 205, 56, 4000, .64, 7), 'weapon/heavy': (.65, 159, 38, 2800, .57, 6),
        'weapon/laser': (1, 936, 184, 2000, .09, 1.25), 'weapon/missile': (.67, 91, 441, 4600, .9, 5),
        'weapon/melee': (.33, 710, 87, 1300, .72, 4), 'weapon/plasma': (.39, 1340, 135, 3400, .24, 5),
        'impact/metal': (.19, 530, 233, 6900, .76, 7), 'impact/shield': (.24, 839, 515, 2200, .23, 5),
        'impact/break': (.49, 1340, 97, 5800, .55, 4), 'impact/hurt': (.32, 132, 46, 950, .55, 6),
        'explosion/burst': (.86, 145, 45, 4700, .88, 6), 'explosion/ship': (2.2, 97, 35, 3800, .9, 5)}
    for name, (d, start, end, high, mix, decay) in specs.items():
        for i in range(3 if name.split('/')[0] in ('weapon','impact','explosion') else 1):
            t = np.arange(round(d*SR))/SR
            u = t/d
            p = tau*np.cumsum(end+(start-end)*np.exp(-4*u))/SR
            tone = np.sin(p+.32*np.sin(2.01*p))+.23*np.sin(p*2.98)
            y = (1-mix)*tone + mix*noise(t, 90, high)*np.exp(-3*u)
            if name.startswith('explosion'):
                y += noise(t, 38, 166)*(.9+.32*np.sin(45*t)) + .48*noise(t, 200, 640)*np.exp(-2*u)
            if name == 'engine/pass':
                y *= np.exp(-((u-.45)*5)**2)
            if name == 'weapon/laser':
                y *= .6+.18*np.cos(t*175)
            y = np.tanh(y*np.exp(-decay*u)*1.3)*np.minimum(1, t/.004)*np.minimum(1, (d-t)/.04)
            export(name+('' if i == 0 else str(i+1)), y)


def score(name, bpm, roots, intensity, motif):
    beat = 60/bpm
    bars = len(roots)
    track = np.zeros((round(SR*beat*4*bars), 2))
    def place(at, y, pan):
        k = round(at*beat*SR) % len(track)
        stereo = y[:, None]*np.sqrt([1-pan, 1+pan])
        n = min(len(y), len(track)-k)
        track[k:k+n] += stereo[:n]
        track[:len(y)-n] += stereo[n:]

    def note(at, midi, length, amp, kind, pan=0):
        t = np.arange(round(length*beat*SR))/SR
        u = t/(length*beat)
        p = tau*440*2**((midi-69)/12)*t
        if kind == 'veil':
            y = (np.sin(p)+.52*np.sin(p*1.003)+.21*np.sin(2*p+.6*np.sin(6*t)))*np.sin(np.pi*u)**1.6
        elif kind == 'bass':
            y = np.tanh(np.sin(p)+.39*np.sin(2*p)+.2*np.sin(3*p))*np.exp(-2*u)
        else:
            y = np.sin(p+1.6*np.exp(-6*u)*np.sin(2.002*p)) * np.exp(-4*u)
        place(at, amp*y*np.minimum(1,t/.011)*np.clip((1-u)*15,0,1), pan)

    for i, root in enumerate(roots):
        at = i*4
        third = 4 if root%12 in (0,5,7,10) else 3
        for j, offset in enumerate([0,7,12+third,21 if third==4 else 22]):
            note(at-.55, root+offset, 5.8, .13, 'veil', [-.37,.35,-.68,.66][j])
        note(at, root-12, 4.3, .25, 'veil')
        for j, step in enumerate(motif):
            if step is None or (i%4 == 3 and j>1): continue
            key = root + [0,third,7,12,12+third,19,24][step]
            note(at+j*.5, key+(12 if i%8 in (4,5) else 0), 2.6, .13 if j%3==0 else .077, 'bell', .42*(-1)**j)
        if intensity:
            for j in range(8):
                if j in (3,6) and intensity<2: continue
                note(at+j*.5, root-12+(12 if j in (3,7) else 0), .44, .19, 'bass')
            for j in ([0, 2.5] if intensity==1 else [0,1.5,2,3.5]):
                t = np.arange(int(.42*SR))/SR
                place(at+j, .47*np.sin(tau*(49*t+2.25*(1-np.exp(-55*t))))*np.exp(-12*t),0)
            for j in range(8 if intensity<3 else 16):
                t = np.arange(4800)/SR
                place(at+j/(2 if intensity<3 else 4),noise(t,5200,11500)*np.exp(-48*t)*(.025+.02*(j%2)),.32*(-1)**j)
            for j in [1,3]:
                t = np.arange(9800)/SR
                place(at+j, .085*(noise(t,650,6900)+np.sin(1190*t))*np.exp(-21*t), .1)
            if intensity>=2:
                for j in [0,.75,1.5,2.75,3.5]:
                    note(at+j,root+7,.46,.115,'bass',-.3)
    for delay, gain in [(1/3,.22),(.75,.12),(1.5,.07)]:
        track += gain*np.roll(track[:,::-1], round(beat*SR*delay), axis=0)
    if name in ('victory', 'defeat'):
        track[:SR//20] *= np.linspace(0, 1, SR//20)[:, None]
        track[-2*SR:] *= np.linspace(1, 0, 2*SR)[:, None]**2
    export('music/'+name, np.tanh(track))


if __name__ == '__main__':
    gates()
    engines()
    effects()
    score('home', 80, [50,46,41,48,50,45,46,48,53,48,50,46,43,45,46,48], 0, [2,None,4,3,None,1,None,2])
    score('orbit', 68, [45,41,48,43,50,45,41,43,45,48,53,43,41,50,48,43], 0, [3,None,None,5,None,None,4,None])
    score('battle', 112, [50,50,46,48,43,46,50,45,50,53,48,46,43,45,46,48], 1, [0,2,None,3,1,None,2,4])
    score('surge', 128, [45,45,41,43,50,48,41,43,45,48,50,53,41,43,47,43], 2, [3,0,2,4,3,2,1,2])
    score('boss', 144, [38,39,38,45,46,43,39,45,38,38,50,48,46,39,43,45], 3, [2,3,0,2,5,4,2,0])
    score('victory', 100, [46,48,53,53], 0, [0,2,3,None,4,None,5,None])
    score('defeat', 65, [50,45,43,38], 0, [4,None,3,None,None,2,0,None])
