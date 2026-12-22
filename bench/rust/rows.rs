// The rows of bench/rows.mori in Rust, from Blood's `bvr` suite (https://github.com/anomalyco/blood,
// Copyright (c) 2026 Anomaly, MIT License). Each gives the same checksum as the Mori.
//
//     rustc -C opt-level=3 bench/rust/rows.rs && ./rows [ROW]
use std::collections::HashMap;
use std::hint::black_box;
use std::time::Instant;

fn mix(mut x: u64) -> u64 {
    x = (x ^ (x >> 30)).wrapping_mul(0xbf58476d1ce4e5b9);
    x = (x ^ (x >> 27)).wrapping_mul(0x94d049bb133111eb);
    x ^ (x >> 31)
}
fn fold(acc: u64, x: u64) -> u64 {
    (acc ^ x).wrapping_mul(0x100000001b3)
}
fn lcg(s: &mut u64) -> u64 {
    *s = s
        .wrapping_mul(6364136223846793005)
        .wrapping_add(1442695040888963407);
    *s
}
fn next31(s: &mut u64) -> u64 {
    lcg(s) >> 33
}

fn vec_push(n: u64) -> u64 {
    let mut v = Vec::new();
    for i in 0..n {
        v.push(i)
    }
    v.len() as u64 ^ v[v.len() - 1]
}
fn vec_index_write(n: u64) -> u64 {
    let mut v = vec![0u64; 4096];
    for i in 0..n {
        v[((i * 7) & 4095) as usize] = i
    }
    v[0] ^ v[4095]
}
fn vec_sum(v: &[u64]) -> u64 {
    v.iter().fold(0u64, |a, x| a.wrapping_add(*x))
}
fn sift(a: &mut [i64], mut root: usize, end: usize) {
    loop {
        let c0 = 2 * root + 1;
        if c0 >= end {
            break;
        }
        let child = if c0 + 1 < end && a[c0] < a[c0 + 1] {
            c0 + 1
        } else {
            c0
        };
        let (ar, ac) = (a[root], a[child]);
        if ar >= ac {
            break;
        }
        a[root] = ac;
        a[child] = ar;
        root = child;
    }
}
fn heapsort(n: u64) -> u64 {
    let mut rng = 2u64;
    let mut a: Vec<i64> = (0..n)
        .map(|_| next31(&mut rng) as i64 - 1073741824)
        .collect();
    let n = a.len();
    for i in (0..n / 2).rev() {
        sift(&mut a, i, n)
    }
    for end in (1..n).rev() {
        a.swap(0, end);
        sift(&mut a, 0, end)
    }
    let mut h = 0u64;
    for (i, x) in a.iter().enumerate() {
        h = h.wrapping_add((*x as u64).wrapping_mul(i as u64 + 1))
    }
    h
}
#[derive(Clone, Copy)]
struct P {
    x: i64,
    y: i64,
    vx: i64,
    vy: i64,
}
const W: i64 = 1048576;
fn particles(n: u64, steps: u64) -> u64 {
    let mut rng = 1u64;
    let mut ps: Vec<P> = (0..n)
        .map(|_| {
            let x = (next31(&mut rng) % W as u64) as i64;
            let y = (next31(&mut rng) % W as u64) as i64;
            let vx = (next31(&mut rng) % 2001) as i64 - 1000;
            let vy = (next31(&mut rng) % 2001) as i64 - 1000;
            P { x, y, vx, vy }
        })
        .collect();
    for _ in 0..steps {
        for i in 0..ps.len() {
            let mut p = ps[i];
            p.vy += 1;
            p.x += p.vx;
            p.y += p.vy;
            if p.x < 0 {
                p.x = -p.x;
                p.vx = -p.vx
            }
            if p.x >= W {
                p.x = 2 * (W - 1) - p.x;
                p.vx = -p.vx
            }
            if p.y < 0 {
                p.y = -p.y;
                p.vy = -p.vy
            }
            if p.y >= W {
                p.y = 2 * (W - 1) - p.y;
                p.vy = -p.vy
            }
            ps[i] = p
        }
    }
    let m = |h: u64, v: i64| h.wrapping_mul(1000003).wrapping_add(v as u64);
    ps.iter()
        .fold(0, |h, p| m(m(m(m(h, p.x), p.y), p.vx), p.vy))
}
fn slot(key: u64, mask: u64) -> u64 {
    (key.wrapping_mul(11400714819323198485) >> 44) & mask
}
fn hashmap(n: u64) -> u64 {
    let mut rng = 3u64;
    let inputs: Vec<u64> = (0..n).map(|_| lcg(&mut rng) | 1).collect();
    let (mut keys, mut vals) = (vec![0u64; 1048576], vec![0u64; 1048576]);
    let mask = keys.len() as u64 - 1;
    for (v, &key) in inputs.iter().enumerate() {
        let mut i = slot(key, mask);
        loop {
            let k = keys[i as usize];
            if k == 0 {
                keys[i as usize] = key;
                vals[i as usize] = v as u64;
                break;
            }
            if k == key {
                vals[i as usize] = v as u64;
                break;
            }
            i = (i + 1) & mask
        }
    }
    let mut h = 14695981039346656037u64;
    for j in 0..2 * n {
        let key = inputs[((j * 7) % n) as usize] ^ if j % 2 == 1 { 2 } else { 0 };
        let mut i = slot(key, mask);
        let found = loop {
            let k = keys[i as usize];
            if k == 0 {
                break 0;
            }
            if k == key {
                break vals[i as usize].wrapping_add(1);
            }
            i = (i + 1) & mask
        };
        h = (h ^ found).wrapping_mul(1099511628211);
    }
    h
}
enum E {
    Div(u32),
    Over(u32),
    Range(u64),
}
#[inline(never)]
fn step(depth: u32, x: u64, trigger: bool, tag: u32) -> Result<u64, E> {
    if depth == 0 {
        if trigger {
            return Err(match tag % 3 {
                0 => E::Div(tag),
                1 => E::Over(tag + 1),
                _ => E::Range(x),
            });
        }
        return Ok((x ^ 0x9e3779b97f4a7c15).wrapping_mul(0xbf58476d1ce4e5b9));
    }
    let d = depth as u64;
    let pre = x.wrapping_add(d.wrapping_mul(0x517cc1b7)) ^ (x >> 13);
    let inner = step(depth - 1, pre, trigger, tag)?;
    Ok((inner ^ pre).wrapping_add(d.wrapping_mul(0x100000001b3)))
}
fn fails(n: u64) -> u64 {
    let depth = black_box(8u32);
    let mut acc = 0xcbf29ce484222325u64;
    for i in 0..n {
        let v = match step(
            depth,
            i.wrapping_mul(0x9e3779b97f4a7c15).wrapping_add(17),
            i % 50 == 0,
            i as u32,
        ) {
            Ok(v) => v,
            Err(E::Div(a)) => a as u64 ^ 0x1111,
            Err(E::Over(c)) => c as u64 ^ 0x2222,
            Err(E::Range(v)) => v ^ 0x3333,
        };
        acc = fold(acc, v);
    }
    acc
}
fn service(n: u64) -> u64 {
    let mut acc = 0xcbf29ce484222325u64;
    for i in 0..n {
        let x = i.wrapping_add(acc >> 33);
        let t = (acc ^ x.wrapping_mul(0x9e3779b97f4a7c15)).wrapping_add(0x517cc1b727220a95);
        acc = (t ^ (t >> 27)).wrapping_mul(0x94d049bb133111eb);
    }
    acc
}
fn hof(xs: &[u64]) -> u64 {
    let (t, f, s) = (
        black_box(16384u64),
        black_box(0x9e3779b97f4a7c15u64),
        black_box(0xbf58476d1ce4e5b9u64),
    );
    xs.iter()
        .filter(|x| (**x & 0xffff) >= t)
        .map(|x| x.wrapping_mul(f) ^ s)
        .fold(0xcbf29ce484222325u64, fold)
}
fn map_insert(n: u64) -> u64 {
    let mut sum = 0u64;
    for p in 0..n / 4096 {
        let mut m = HashMap::new();
        for i in 0..4096u64 {
            m.insert((i + p) * 2654435761, i);
        }
        sum =
            sum.wrapping_add(m.len() as u64 + m.get(&((p + 5) * 2654435761)).copied().unwrap_or(0));
    }
    sum
}
fn count_words(n: u64) -> u64 {
    let words: Vec<String> = (0..256).map(|i| format!("word{}", i + 100)).collect();
    let mut m: HashMap<String, u64> = HashMap::new();
    for i in 0..n {
        let w = &words[((i * 7) & 255) as usize];
        if let Some(c) = m.get_mut(w) {
            *c += 1
        } else {
            m.insert(w.clone(), 1);
        }
    }
    m.len() as u64 ^ m[&words[3]]
}
fn str_join(n: u64) -> u64 {
    let parts: Vec<String> = (0..8).map(|i| format!("part{i}")).collect();
    let seps: Vec<String> = (0..64).map(|k| format!(",{k}")).collect();
    let mut h = 0xcbf29ce484222325u64;
    for i in 0..n {
        let j = parts.join(&seps[(i & 63) as usize]);
        h = fold(h, j.len() as u64 ^ i);
        for b in j.bytes() {
            h = fold(h, b as u64)
        }
    }
    h
}
fn sort_u64(n: u64) -> u64 {
    let mut sum = 0u64;
    for p in 0..n / 4096 {
        let mut v: Vec<u64> = (0..4096).map(|i| mix((p << 12) | i)).collect();
        v.sort();
        let mut w = 0u64;
        for i in 0..4095usize {
            w = w.wrapping_mul(31).wrapping_add(v[i]);
            if v[i] > v[i + 1] {
                w = w.wrapping_add(i as u64 + 1)
            }
        }
        w = w.wrapping_mul(31).wrapping_add(v[4095]);
        sum = sum.wrapping_add(w);
    }
    sum
}
fn main() {
    let words: Vec<u64> = (0..4000000).map(mix).collect();
    let hx: Vec<u64> = (0..500000).map(|i: u64| mix(i + 0x517cc1b7)).collect();
    let rows: Vec<(&str, Box<dyn Fn() -> u64>)> = vec![
        ("vec_sum_i64", Box::new(|| vec_sum(&words))),
        ("vec_push", Box::new(|| vec_push(black_box(4000000)))),
        (
            "vec_index_write",
            Box::new(|| vec_index_write(black_box(4000000))),
        ),
        ("vec_sort_u64", Box::new(|| sort_u64(black_box(262144)))),
        ("heapsort", Box::new(|| heapsort(black_box(1048576)))),
        (
            "particles",
            Box::new(|| particles(black_box(4096), black_box(20000))),
        ),
        ("hashmap", Box::new(|| hashmap(black_box(262144)))),
        ("closure_hof_chain", Box::new(|| hof(&hx))),
        ("fails_propagate", Box::new(|| fails(black_box(200000)))),
        ("service_dispatch", Box::new(|| service(black_box(2000000)))),
        (
            "map_insert_u64",
            Box::new(|| map_insert(black_box(4194304))),
        ),
        (
            "map_count_words",
            Box::new(|| count_words(black_box(2000000))),
        ),
        ("str_join", Box::new(|| str_join(black_box(200000)))),
    ];
    let only = std::env::args().nth(1);
    for (name, f) in rows {
        if only.as_deref().is_some_and(|o| o != name) {
            continue;
        }
        let mut ns = vec![];
        let mut ck = 0;
        for _ in 0..5 {
            let t = Instant::now();
            ck = f();
            ns.push(t.elapsed())
        }
        ns.sort();
        println!("{name}\t{ck}\t{:.2?}", ns[2]);
    }
}
