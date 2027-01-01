#include "SHParse.h"
#include <string.h>

// يوحّد الحروف: أإآ->ا ، ة->ه ، ى->ي ، ويحذف التشكيل ويحوّل ٠-٩ و۰-۹ إلى 0-9
static void normalize(const char *s, char *d, size_t cap) {
    const unsigned char *p = (const unsigned char *)s;
    size_t n = 0;
    while (*p && n + 3 < cap) {
        if (*p < 0x80) {
            d[n++] = (*p >= '0' && *p <= '9') ? (char)*p : ' ';
            p++;
        } else if ((*p & 0xE0) == 0xC0 && p[1]) {
            unsigned c = ((p[0] & 0x1F) << 6) | (p[1] & 0x3F);
            p += 2;
            if ((c >= 0x64B && c <= 0x65F) || c == 0x640 || c == 0x670) continue;
            if (c >= 0x660 && c <= 0x669) { d[n++] = (char)('0' + c - 0x660); continue; }
            if (c >= 0x6F0 && c <= 0x6F9) { d[n++] = (char)('0' + c - 0x6F0); continue; }
            if (c == 0x60C || c == 0x61B || c == 0x61F) { d[n++] = ' '; continue; }
            if (c == 0x622 || c == 0x623 || c == 0x625) c = 0x627;
            if (c == 0x629) c = 0x647;
            if (c == 0x649) c = 0x64A;
            d[n++] = (char)(0xC0 | (c >> 6));
            d[n++] = (char)(0x80 | (c & 0x3F));
        } else {
            d[n++] = ' ';
            p++;
        }
    }
    d[n] = 0;
}

static const struct { const char *w; int v; } words[] = {
    {"صفر",0},{"زيرو",0},
    {"واحد",1},{"وحده",1},{"واحده",1},
    {"اثنين",2},{"اثنان",2},{"ثنين",2},{"ثنتين",2},{"اتنين",2},
    {"ثلاثه",3},{"ثلاث",3},{"تلاته",3},{"تلات",3},
    {"اربعه",4},{"اربع",4},{"خمسه",5},{"خمس",5},{"سته",6},{"ست",6},
    {"سبعه",7},{"سبع",7},{"ثمانيه",8},{"ثمان",8},{"ثمانه",8},{"تمانيه",8},{"ثماني",8},
    {"تسعه",9},{"تسع",9},{"عشره",10},{"عشر",10},
    {"احدعش",11},{"حدعش",11},{"دعش",11},{"احدعشر",11},
    {"اثنعش",12},{"ثنعش",12},{"اطنعش",12},{"اثناعشر",12},
    {"ثلطعش",13},{"ثلاثطعش",13},{"تلطعش",13},
    {"اربطعش",14},{"اربعطعش",14},{"اربعتعش",14},
    {"خمسطعش",15},{"خمستعش",15},{"سطعش",16},{"ستطعش",16},{"ستعش",16},
    {"سبعطعش",17},{"سبعتعش",17},{"ثمنطعش",18},{"ثمانطعش",18},{"ثمنتعش",18},
    {"تسعطعش",19},{"تسعتعش",19},
    {"عشرين",20},{"عشرون",20},{"ثلاثين",30},{"ثلاثون",30},{"تلاتين",30},
    {"اربعين",40},{"اربعون",40},{"خمسين",50},{"خمسون",50},{"ستين",60},{"ستون",60},
    {"سبعين",70},{"سبعون",70},{"ثمانين",80},{"ثمانون",80},{"تمانين",80},
    {"تسعين",90},{"تسعون",90},{"ثامنين",80},{"ثامنون",80},
    {"ميه",100},{"مئه",100},{"مائه",100},
    {"ميتين",200},{"مئتين",200},{"مئتان",200},{"ميتان",200},{"مائتين",200},{"مائتان",200},
    {"ثلاثميه",300},{"ثلثميه",300},{"تلتميه",300},{"ثلاثمئه",300},{"ثلاثمائه",300},
    {"اربعميه",400},{"اربعمئه",400},{"اربعمائه",400},
    {"خمسميه",500},{"خمسمئه",500},{"خمسمائه",500},
    {"ستميه",600},{"ستمئه",600},{"ستمائه",600},
    {"سبعميه",700},{"سبعمئه",700},{"سبعمائه",700},
    {"ثمنميه",800},{"ثمانميه",800},{"تمنميه",800},{"ثمانمئه",800},{"ثمانمائه",800},
    {"تسعميه",900},{"تسعمئه",900},{"تسعمائه",900},
};

static int value(const char *t) {
    if (*t >= '0' && *t <= '9') {
        int v = 0;
        int len = 0;
        for (; *t >= '0' && *t <= '9'; t++, len++) if (len < 4) v = v * 10 + (*t - '0');
        return (*t || len > 3) ? -1 : v;
    }
    for (size_t i = 0; i < sizeof words / sizeof words[0]; i++)
        if (!strcmp(t, words[i].w)) return words[i].v;
    return -1;
}

static int isDigits(const char *t) { return *t >= '0' && *t <= '9'; }

// قيمة الكلمة مع أو بدون واو العطف في أولها
static int wordAt(const char *t, int *hasWaw) {
    int v = value(t);
    *hasWaw = 0;
    if (v < 0 && !strncmp(t, "و", 2)) { v = value(t + 2); *hasWaw = v >= 0; }
    return v;
}

// يقرأ عدداً أقل من 100 يبدأ من tok[*i] ، ويعيد -1 إن لم يوجد
static int below100(char **tok, int n, int *i) {
    int w;
    if (*i >= n) return -1;
    int v = wordAt(tok[*i], &w);
    if (v < 0 || v >= 100) return -1;
    int spoken = !isDigits(tok[*i] + (w ? 2 : 0));
    (*i)++;
    if (!spoken || v < 1 || v > 9 || *i >= n) return v;
    // "ثلاثه عشر" = 13
    if (!strcmp(tok[*i], "عشر") || !strcmp(tok[*i], "عشره")) { (*i)++; return v + 10; }
    // "خمسه وعشرين" = 25
    const char *next = NULL;
    int skip = 1;
    if (!strncmp(tok[*i], "و", 2) && tok[*i][2]) next = tok[*i] + 2;
    if (!strcmp(tok[*i], "و") && *i + 1 < n) { next = tok[*i + 1]; skip = 2; }
    int t = next ? value(next) : -1;
    if (t >= 20 && t <= 90 && t % 10 == 0) { *i += skip; v += t; }
    return v;
}

int sh_parse_numbers(const char *utf8, int *out, int max) {
    char buf[8192];
    char *tok[1024], *save = NULL;
    int n = 0, count = 0;
    normalize(utf8, buf, sizeof buf);
    for (char *t = strtok_r(buf, " ", &save); t && n < 1024; t = strtok_r(NULL, " ", &save)) tok[n++] = t;

    for (int i = 0; i < n && count < max;) {
        int w, v = wordAt(tok[i], &w);
        if (v < 0) { i++; continue; }
        // "ثلاث ميه" = 300
        if (v >= 2 && v <= 9 && i + 1 < n && value(tok[i + 1]) == 100 && !isDigits(tok[i + 1])) {
            v *= 100; i += 2;
        } else if (v >= 100) {
            i++;
        } else {
            v = below100(tok, n, &i);
            if (v >= 0) out[count++] = v; else i++;
            continue;
        }
        // "ميه سبعه وثمانين" = 187
        if (v % 100 == 0 && i < n) {
            int j = i, waw = 0;
            if (!strcmp(tok[j], "و")) { waw = 1; j++; }
            int w2 = 0;
            if (j < n && wordAt(tok[j], &w2) >= 0) {
                int rest = below100(tok, n, &j);
                // بدون واو لا نجمع إلا عدداً من خانتين، وإلا فهما رقمان
                if (rest > 0 && (waw || w2 || rest > 10)) { v += rest; i = j; }
            }
        }
        if (v <= 999) out[count++] = v;
    }
    return count;
}
