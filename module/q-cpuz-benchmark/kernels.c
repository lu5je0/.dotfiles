#include <math.h>
#include <stdint.h>

#if defined(__AVX512F__)
#define WIDTH 64
#elif defined(__AVX__)
#define WIDTH 32
#else
#define WIDTH 16
#endif

typedef double pack __attribute__((vector_size(WIDTH)));

static inline pack rotate(pack x) {
#if WIDTH == 64
    return __builtin_shufflevector(x, x, 1, 2, 3, 4, 5, 6, 7, 0);
#elif WIDTH == 32
    return __builtin_shufflevector(x, x, 1, 2, 3, 0);
#else
    return __builtin_shufflevector(x, x, 1, 0);
#endif
}

// 参考 AIDA64 Stress FPU 的平方减法、通道轮换和成对校验。
// 初值分别读取，防止编译器合并两条应当独立执行的计算链。
uint64_t fpu(double *checksum) {
    enum { chains = 12, lanes = WIDTH / sizeof(double), rounds = 1 << 20 };
    volatile pack seed[chains / 2], scratch[chains / 2];
    pack x[chains];
    for (int i = 0; i < chains / 2; i++) {
        pack v = {0};
        for (int j = 0; j < lanes; j++)
            v[j] = 0.125 + (i * lanes + j) * 0.017;
        seed[i] = v;
        x[i] = seed[i];
        x[i + chains / 2] = seed[i];
    }

    // 常数略小于 2，保持有界的混沌迭代。交错执行向量运算和 L1 写入。
    for (int n = 0; n < rounds; n++) {
        #pragma GCC unroll 6
        for (int i = 0; i < chains; i += 2) {
            x[i] = x[i] * x[i] - 1.99997;
            x[i + 1] = rotate(x[i + 1] * x[i + 1] - 1.99997);
            scratch[i / 2] = x[i];
        }
    }

    double sum = 0;
    for (int i = 0; i < chains / 2; i++) {
        for (int j = 0; j < lanes; j++) {
            double value = x[i][j];
            if (value != x[i + chains / 2][j] || fabs(value) > 2) {
                *checksum = NAN;
                return 0;
            }
            sum += fabs(value);
        }
    }
    *checksum = sum + fabs(scratch[0][0]);
    return 2ULL * chains * lanes * rounds;
}

typedef struct { double x, y, z; } vec;

static inline vec sub(vec a, vec b) {
    return (vec){a.x - b.x, a.y - b.y, a.z - b.z};
}

static inline vec advance(vec a, vec d, double t) {
    return (vec){a.x + d.x * t, a.y + d.y * t, a.z + d.z * t};
}

static inline double dot(vec a, vec b) {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}

static inline vec unit(vec d) {
    double r = 1 / sqrt(dot(d, d));
    return (vec){d.x * r, d.y * r, d.z * r};
}

static const struct { vec center; double radius; } scene[] = {
    {{0, -1001, 0}, 1000}, {{-1.25, 0, 0}, 1},
    {{0.9, -0.2, 0.5}, 0.8}, {{0, -0.5, -1.5}, 0.5},
    {{-0.4, -0.68, 1.1}, 0.32}, {{2.2, 0.4, -1.7}, 1.4},
};

static int hit(vec origin, vec dir, double *distance) {
    int nearest = -1;
    for (unsigned i = 0; i < sizeof(scene) / sizeof(scene[0]); i++) {
        vec v = sub(scene[i].center, origin);
        double b = dot(v, dir);
        double disc = b * b - dot(v, v) + scene[i].radius * scene[i].radius;
        if (disc <= 0) continue;
        double t = b - sqrt(disc);
        if (t > 1e-6 && t < *distance) {
            *distance = t;
            nearest = i;
        }
    }
    return nearest;
}

// 固定场景，每个像素追踪主光线、平行光阴影和镜面反射。只统计主采样。
uint64_t raytrace(double *checksum) {
    enum { width = 256, height = 192 };
    vec light = unit((vec){-1, 2, 1});
    double sum = 0;
    for (int y = 0; y < height; y++) {
        for (int x = 0; x < width; x++) {
            vec origin = {0, 0.65, 5};
            vec dir = unit((vec){x + 0.5 - width / 2, y + 0.5 - 120, -216});
            double weight = 1;
            for (int depth = 0; depth < 4; depth++) {
                double t = INFINITY;
                int i = hit(origin, dir, &t);
                if (i < 0) {
                    sum += weight * (0.5 + 0.4 * dir.y);
                    break;
                }
                origin = advance(origin, dir, t);
                vec normal = unit(sub(origin, scene[i].center));
                double diffuse = dot(normal, light);
                double shadow = INFINITY;
                if (diffuse > 0 && hit(origin, light, &shadow) < 0)
                    sum += weight * 0.7 * diffuse;
                dir = advance(dir, normal, -2 * dot(dir, normal));
                weight *= 0.3;
            }
        }
    }
    *checksum = sum;
    return width * height;
}
