#include <ruby.h>

#include "line_coverage.h"

/*
 * Per-test line coverage with one-shot traps.
 *
 * A line ran when any instruction the iseq line table maps to it ran. The sites of an
 * iseq in repository code are the first instruction of every run of instructions on one
 * line, plus every instruction inside such a run where control can enter other than by
 * falling through: a jump target, a catch table continuation, an optional-argument
 * entry. A site is armed by adding the trap event to the event flags of its insn-info
 * entry and switching its instruction to the trace variant, so the VM calls one hook
 * when it runs. The hook records the line for the context the running fiber
 * carries (a test, a suite fixture, or none), then disarms the site once every open
 * context has recorded it: it clears the trap event and restores the untraced
 * instruction unless the VM still dispatches another event there. Sites disarmed this
 * way are re-armed when a context opens and when the last open context closes, so code
 * that runs outside every context is recorded as unowned. Steady-state code runs
 * untraced; the cost is one trap per distinct (context, line). A line that runs with no
 * context while a context that already recorded it is open is not recorded as unowned.
 *
 * The trap event is RUBY_EVENT_COVERAGE_BRANCH, which only Ruby's branch coverage
 * uses. In code compiled under branch coverage, every instruction that is not a branch
 * gets an extra counter that Coverage never reports, so Ruby's branch hook stays harmless
 * on traps. Sites at branch targets are shared: Ruby keeps them traced, so the hook runs
 * on every execution there and returns early unless the site is armed.
 *
 * Initialiser code (a file's top level and the class and module bodies nested in it
 * through class and module bodies only) records into the file's initialiser lines once
 * per process and is never re-armed. For a repository file that finished loading before
 * the start, the collector compiles the file's source again without running it, and
 * records the lines of every initialiser iseq that must have run whole: one without
 * branches, held only by such iseqs.
 *
 * Code compiled by YJIT never runs trace instructions, so it would ignore re-armed
 * sites. From the first context on, while YJIT is on, every pc where YJIT can enter a
 * repository iseq holds a trace instruction (a guard), which keeps repository code
 * interpreted. Stopping the collector leaves the guards in place. Enabling a TracePoint
 * for a target makes YJIT throw away all the code it compiled, so the public-line route
 * never enables one while YJIT is on: it moves to the global trap hook instead.
 *
 * Contexts reach other threads and fibers through fiber storage (Ruby 3.2+), which
 * Ruby copies into every thread and fiber a context creates.
 */

#if defined(DD_CI_LINE_COVERAGE) && defined(HAVE_RB_EXECUTION_CONTEXT_STORAGE)
#define DD_CI_LINE_COVERAGE_SUPPORTED 1
#endif

#ifndef DD_CI_LINE_COVERAGE_SUPPORTED

static VALUE supported_p(VALUE self) { return Qfalse; }

void Init_dd_ci_line_coverage(void) {
  VALUE mDatadog = rb_define_module("Datadog");
  VALUE mCI = rb_define_module_under(mDatadog, "CI");
  VALUE mTIA = rb_define_module_under(mCI, "TestImpactAnalysis");
  VALUE mCoverage = rb_define_module_under(mTIA, "Coverage");
  VALUE mLineCollector = rb_define_module_under(mCoverage, "LineCollector");
  rb_define_singleton_method(mLineCollector, "supported?", supported_p, 0);
  rb_define_singleton_method(mLineCollector, "yjit_supported?", supported_p, 0);
}

#else

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wattributes"
#pragma GCC diagnostic ignored "-Wpragmas"
#pragma GCC diagnostic ignored "-Wexpansion-to-defined"
#include <vm_core.h>
#pragma GCC diagnostic pop

#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
#include <iseq.h>
#pragma GCC diagnostic pop

#include <ruby/debug.h>
#include <ruby/encoding.h>
#include <ruby/thread.h>
#include <ruby/version.h>
#include <ruby/vm.h>

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

/* Generated into insns_info.inc, which the private headers do not ship; exported by
 * libruby for debuggers. */
extern const uint8_t rb_vm_insn_len_info[];
extern const char rb_vm_insn_op_base[];
extern const unsigned short rb_vm_insn_op_offset[];

#if RUBY_API_VERSION_MAJOR == 3 && RUBY_API_VERSION_MINOR < 3
/* Ruby 3.2 exports it, but declares it in gc.h, which datadog-ruby_core_source does not ship. */
void rb_objspace_each_objects(int (*callback)(void *start, void *end, size_t stride, void *data), void *data);
#endif

#define OPERAND_TYPE_ISEQ 'S'
#define OPERAND_TYPE_OFFSET 'O'
#define OPERAND_TYPE_CDHASH 'H'

/* Defined in internal/thread.h, which the private headers do not ship. */
#ifndef COVERAGE_INDEX_BRANCHES
#define COVERAGE_INDEX_BRANCHES 1
#endif

enum site_flag {
  SITE_INIT = 1 << 0,          /* initialiser code */
  SITE_ARMED = 1 << 1,         /* traps on its next execution */
  SITE_PLAIN_UNKNOWN = 1 << 2, /* already traced when found; untraced encoding unknown */
  SITE_DIRTY = 1 << 3,         /* disarmed, re-armed when the next context opens */
  SITE_INIT_SEEN = 1 << 4,     /* initialiser line recorded */
  SITE_ENTRY_FLAGGED = 1 << 5, /* we set the trap event in its entry */
  SITE_SHARED = 1 << 6,        /* Ruby's Coverage set the trap event in its entry */
  SITE_GUARD = 1 << 7,         /* keeps YJIT out of its iseq: never untraced */
};

typedef struct {
  VALUE *slot;  /* the instruction in iseq_encoded */
  VALUE plain;  /* encoding to restore on disarm */
  VALUE trace;  /* encoding that traps */
  struct iseq_insn_info_entry *entry;
  uint32_t pos;
  uint32_t record;
  uint32_t line;
  uint16_t insn;
  uint8_t flags;
} site_t;

/* Above any instruction number the VM defines; insns.inc is not shipped. */
#define INSN_TABLE_SIZE 512

typedef struct {
  const rb_iseq_t *iseq;
  uint32_t file;
  uint32_t first_site;
  uint32_t site_count;
  uint32_t first_guard;
  uint32_t guard_count;
  bool original_kept;  /* arm_iseq left its decoded instructions for attach_local_trap */
  long guards_checked; /* serial of the context whose opening last checked the guards */
} iseq_record_t;

/* An armed iseq in the map, with what a trap needs next to the key: a trap then reads no
 * record, which would mostly miss the cache. */
typedef struct {
  uintptr_t iseq; /* 0: empty slot */
  uint32_t record;
  uint32_t file;
  uint32_t first_site;
  uint32_t site_count;
  uint32_t last_site; /* the last site that trapped: an iseq's lines mostly trap in order */
} armed_iseq_t;

/* A YJIT guard: a trace instruction at a pc where YJIT can enter an iseq. */
typedef struct {
  VALUE *slot;
  VALUE value;
} guard_t;

typedef struct {
  uint8_t *bytes;
  uint32_t length;
} line_bitmap_t;

typedef struct {
  VALUE path; /* repository-relative */
  line_bitmap_t init_lines;
  line_bitmap_t suite_setup_lines;
  line_bitmap_t scratch;
  /* initialiser lines of a file loaded before a start that may not have run */
  line_bitmap_t initialisers_left;
  uint32_t scratch_epoch;
  /* the file's lines, read when eval code first names the file (see file_line_count) */
  uint32_t line_count;
  bool line_count_known;
  /* the collector saw the file load, or credited its initialisers at a start */
  bool initialisers_known;
} file_t;

/* A site a context recorded, with its file and line: reading a context back then touches
 * no site, which would mostly miss the cache. */
typedef struct {
  uint32_t site;
  uint32_t file;
  uint32_t line;
} hit_t;

typedef struct {
  long serial; /* 0: free slot */
  bool open;
  bool fixture;
  uint64_t *bits; /* one bit per site */
  hit_t *hits;    /* sites recorded, in order */
  size_t hit_count;
  size_t hit_capacity;
} context_t;

typedef struct {
  uint32_t *items;
  size_t count;
  size_t capacity;
} id_vector_t;

/* The parts of the lines outside contexts, in the order LineCollector.shared returns them. */
enum { SHARED_INIT, SHARED_SUITE_SETUP, SHARED_UNOWNED, SHARED_PART_COUNT };

/* The exit! methods that a process that registers a record replaces (see hook_exit_bang). */
enum { EXIT_BANG_OF_KERNEL_INSTANCES, EXIT_BANG_OF_KERNEL, EXIT_BANG_OF_PROCESS, EXIT_BANG_COUNT };

/* A record of a context that the process writes when the VM exits (see write_exit_records). */
typedef struct {
  char *prefix; /* the record's path without ".<pid>.lines" */
  size_t prefix_length;
  long serial;
  /* When the record holds only the lines outside contexts added since it was registered:
   * those lines then, SHARED_PART_COUNT bitmaps per file. NULL when it holds all of them. */
  line_bitmap_t *baseline;
  size_t baseline_file_count;
} exit_record_t;

static struct {
  bool started;
  bool compile_hook_installed;
  bool trap_hook_installed;
  bool yjit_guarded; /* every armed iseq has its YJIT guards */
  VALUE root;          /* realpath of the repository root, with a trailing '/' */
  VALUE ignored_paths; /* realpath prefixes excluded on top of the dependency directories */
  VALUE path_cache;    /* iseq path -> file index (Integer) or false */
  VALUE files_by_path; /* repository-relative path -> file index (Integer) */
  VALUE context_key;   /* fiber storage key */
  VALUE compile_options; /* for compiling files loaded before the start */
  bool crediting_loaded_files;

  site_t *sites;
  size_t site_count;
  size_t site_capacity;
  /* each site's pos, by site index: searching them touches few cache lines */
  uint32_t *site_positions;
  size_t position_capacity;

  iseq_record_t *records;
  size_t record_count;
  size_t record_capacity;

  guard_t *guards;
  size_t guard_count;
  size_t guard_capacity;

  /* branch counter array -> index of the counter added for non-branch instructions */
  st_table *spare_counters;
  VALUE *spare_counter_arrays; /* kept alive and pinned: their addresses are table keys */
  size_t spare_counter_array_count;
  size_t spare_counter_array_capacity;

  /* open addressing by iseq pointer */
  armed_iseq_t *map;
  size_t map_capacity;
  size_t map_count;
  /* the last lookup, NULL entry for an iseq that is not armed; consecutive traps usually
   * come from one iseq */
  const rb_iseq_t *cached_iseq;
  armed_iseq_t *cached_entry;

  file_t *files;
  size_t file_count;
  size_t file_capacity;

  context_t *contexts;
  size_t context_count;
  size_t context_capacity;
  long next_serial;
  uint32_t *open_contexts;
  size_t open_count;
  size_t open_capacity;

  size_t bit_words; /* words in every site bitset */
  uint64_t *unowned_bits;
  id_vector_t unowned_hits;
  id_vector_t dirty;
  id_vector_t touched; /* files with lines in the record being built */
  uint32_t epoch;

  exit_record_t *exit_records; /* in the order they were registered */
  size_t exit_record_count;
  size_t exit_record_capacity;
  bool exit_hook_registered;
  bool exit_bang_hooked;
  /* per exit! the collector replaced, the definition it replaced if that is not Ruby's own */
  VALUE exit_bang_replaced[EXIT_BANG_COUNT];

  /* the GC count after the last event flag sync, and whether a GC was still running then */
  size_t gc_count_at_flag_sync;
  bool gc_running_at_flag_sync;
  rb_vm_t *vm;
  bool ractor_seen; /* a Ractor other than the main one ran while the collector watched */
  rb_internal_thread_event_hook_t *thread_start_hook;

  /* untraced encoding by instruction number, learned while arming; 0 while unknown */
  VALUE plain_by_insn[INSN_TABLE_SIZE];
  size_t plain_known;

  struct {
    unsigned long hook_calls;
    unsigned long foreign_calls;
    unsigned long idle_calls;
    unsigned long iseqs_skipped;
    unsigned long guard_repairs;
    unsigned long yjit_invalidations;
    unsigned long entry_aliases;
    unsigned long traps;
    unsigned long init_traps;
    unsigned long unowned_traps;
    unsigned long kept_armed;
    unsigned long disarms;
    unsigned long rearms;
    unsigned long iseqs_armed;
    unsigned long iseqs_scanned;
    unsigned long allocation_failures;
    unsigned long event_flag_syncs;
    unsigned long gc_event_flag_syncs;
    double discovery_seconds;
    unsigned long loaded_files; /* repository files loaded before a start, compiled again */
    unsigned long loaded_file_failures;
    unsigned long loaded_files_with_branches;
    unsigned long loaded_lines_credited;
    unsigned long loaded_lines_left;
    double loaded_files_seconds;
  } stats;
} st;

static VALUE state_holder = Qnil;

static inline file_t *site_file(const site_t *site) { return &st.files[st.records[site->record].file]; }

/* YJIT exists only in some builds, so its symbols are looked up at runtime. */
#if RUBY_API_VERSION_MAJOR == 3 && RUBY_API_VERSION_MINOR < 3
static bool (*yjit_enabled_function)(void);
#else
static const bool *yjit_enabled_variable;
#endif
static void (*yjit_invalidate_all)(void);

static bool yjit_enabled(void) {
#if RUBY_API_VERSION_MAJOR == 3 && RUBY_API_VERSION_MINOR < 3
  return yjit_enabled_function && yjit_enabled_function();
#else
  return yjit_enabled_variable && *yjit_enabled_variable;
#endif
}

/* rb_gc_disable_no_rest is internal, so it is looked up at runtime too. */
static VALUE (*gc_disable_no_rest_function)(void);

/* Stops the GC from starting a collection, like rb_gc_disable, but does not finish the one
 * in progress first: finishing it can take milliseconds. Without the internal function, it
 * is rb_gc_disable. */
static VALUE gc_disable_no_rest(void) {
  return gc_disable_no_rest_function ? gc_disable_no_rest_function() : rb_gc_disable();
}

static bool vm_functions_looked_up = false;

static void look_up_vm_functions(void) {
  if (vm_functions_looked_up) return;
  vm_functions_looked_up = true;
#if RUBY_API_VERSION_MAJOR == 3 && RUBY_API_VERSION_MINOR < 3
  yjit_enabled_function = (bool (*)(void))dlsym(RTLD_DEFAULT, "rb_yjit_enabled_p");
#else
  yjit_enabled_variable = (const bool *)dlsym(RTLD_DEFAULT, "rb_yjit_enabled_p");
#endif
  yjit_invalidate_all = (void (*)(void))dlsym(RTLD_DEFAULT, "rb_yjit_tracing_invalidate_all");
  gc_disable_no_rest_function = (VALUE (*)(void))dlsym(RTLD_DEFAULT, "rb_gc_disable_no_rest");
}

/* Sets up what the collector needs at its first start, so that loading the extension runs
 * no line-coverage code. */
static void prepare_state(const char *caller);
/* The call that prepared the state: "start" or "record"; NULL until then. */
static const char *prepared_by = NULL;

/* ---- small containers --------------------------------------------------- */

static bool grow(void **items, size_t *capacity, size_t needed, size_t item_size) {
  if (needed <= *capacity) return true;
  size_t new_capacity = *capacity ? *capacity : 64;
  while (new_capacity < needed) new_capacity *= 2;
  void *grown = realloc(*items, new_capacity * item_size);
  if (!grown) {
    st.stats.allocation_failures++;
    return false;
  }
  *items = grown;
  *capacity = new_capacity;
  return true;
}

static bool id_vector_push(id_vector_t *vector, uint32_t id) {
  if (!grow((void **)&vector->items, &vector->capacity, vector->count + 1, sizeof(uint32_t))) return false;
  vector->items[vector->count++] = id;
  return true;
}

static inline bool bit_test(const uint64_t *bits, uint32_t id) { return (bits[id >> 6] >> (id & 63)) & 1; }

/* Sets the bit; returns whether it was already set. */
static inline bool bit_test_and_set(uint64_t *bits, uint32_t id) {
  uint64_t mask = (uint64_t)1 << (id & 63);
  bool was_set = (bits[id >> 6] & mask) != 0;
  bits[id >> 6] |= mask;
  return was_set;
}

static inline void bit_clear(uint64_t *bits, uint32_t id) { bits[id >> 6] &= ~((uint64_t)1 << (id & 63)); }

static bool line_bitmap_reserve(line_bitmap_t *bitmap, uint32_t length) {
  if (length <= bitmap->length) return true;
  uint32_t new_length = bitmap->length ? bitmap->length : 16;
  while (new_length < length) new_length *= 2;
  uint8_t *grown = realloc(bitmap->bytes, new_length);
  if (!grown) {
    st.stats.allocation_failures++;
    return false;
  }
  memset(grown + bitmap->length, 0, new_length - bitmap->length);
  bitmap->bytes = grown;
  bitmap->length = new_length;
  return true;
}

static bool line_bitmap_set(line_bitmap_t *bitmap, uint32_t line) {
  uint32_t byte = line >> 3;
  if (!line_bitmap_reserve(bitmap, byte + 1)) return false;
  /* Java order: bit (line & 7) of byte (line >> 3). */
  bitmap->bytes[byte] |= (uint8_t)(1 << (line & 7));
  return true;
}

static uint32_t line_bitmap_used_length(const line_bitmap_t *bitmap) {
  uint32_t length = bitmap->length;
  while (length > 0 && bitmap->bytes[length - 1] == 0) length--;
  return length;
}

static void line_bitmap_or(line_bitmap_t *target, const line_bitmap_t *source) {
  uint32_t length = line_bitmap_used_length(source);
  if (!line_bitmap_reserve(target, length)) return;
  for (uint32_t byte = 0; byte < length; byte++) target->bytes[byte] |= source->bytes[byte];
}

/* ---- iseq map ------------------------------------------------------------ */

static inline size_t map_slot(uintptr_t key, size_t capacity) {
  return (size_t)(((uint64_t)(key >> 4) * 11400714819323198485ull) >> 20) & (capacity - 1);
}

static armed_iseq_t *map_find(const rb_iseq_t *iseq) {
  if (!st.map_capacity) return NULL;
  uintptr_t key = (uintptr_t)iseq;
  size_t index = map_slot(key, st.map_capacity);
  for (;;) {
    armed_iseq_t *entry = &st.map[index];
    if (entry->iseq == key) return entry;
    if (entry->iseq == 0) return NULL;
    index = (index + 1) & (st.map_capacity - 1);
  }
}

static void map_insert_unchecked(const armed_iseq_t *armed) {
  size_t index = map_slot(armed->iseq, st.map_capacity);
  while (st.map[index].iseq != 0 && st.map[index].iseq != armed->iseq) index = (index + 1) & (st.map_capacity - 1);
  if (st.map[index].iseq == 0) st.map_count++;
  st.map[index] = *armed;
}

static bool map_put(const iseq_record_t *record, uint32_t record_index) {
  if ((st.map_count + 1) * 2 > st.map_capacity) {
    size_t old_capacity = st.map_capacity;
    armed_iseq_t *old_map = st.map;
    size_t new_capacity = old_capacity ? old_capacity * 2 : 4096;
    armed_iseq_t *map = calloc(new_capacity, sizeof(armed_iseq_t));
    if (!map) {
      st.stats.allocation_failures++;
      return false;
    }
    st.map = map;
    st.map_capacity = new_capacity;
    st.map_count = 0;
    for (size_t i = 0; i < old_capacity; i++) {
      if (old_map[i].iseq) map_insert_unchecked(&old_map[i]);
    }
    free(old_map);
  }
  armed_iseq_t armed = {
      .iseq = (uintptr_t)record->iseq,
      .record = record_index,
      .file = record->file,
      .first_site = record->first_site,
      .site_count = record->site_count,
      /* Wraps for the first site: the hint then names the first site. */
      .last_site = record->first_site - 1,
  };
  map_insert_unchecked(&armed);
  /* The cache may hold this address as unknown, or point into the old table. */
  st.cached_iseq = NULL;
  st.cached_entry = NULL;
  return true;
}

/* ---- encodings ------------------------------------------------------------ */

/* The VM only switches an instruction to its trace variant when its entry carries an
 * enabled event, so an instruction whose entry carries none shows its untraced encoding. */
static void plain_learn(VALUE insn, VALUE plain) {
  if (insn >= INSN_TABLE_SIZE || st.plain_by_insn[insn]) return;
  st.plain_by_insn[insn] = plain;
  st.plain_known++;
}

static bool plain_for(const site_t *site, VALUE *plain) {
  if (site->insn >= INSN_TABLE_SIZE || !st.plain_by_insn[site->insn]) return false;
  *plain = st.plain_by_insn[site->insn];
  return true;
}

/* ---- bitsets -------------------------------------------------------------- */

static bool resize_bitset(uint64_t **bits, size_t old_words, size_t new_words) {
  uint64_t *grown = realloc(*bits, new_words * sizeof(uint64_t));
  if (!grown) {
    st.stats.allocation_failures++;
    return false;
  }
  memset(grown + old_words, 0, (new_words - old_words) * sizeof(uint64_t));
  *bits = grown;
  return true;
}

/* Makes every site bitset hold `site_count` bits. */
static bool ensure_bit_capacity(size_t site_count) {
  size_t needed = (site_count + 63) / 64;
  if (needed <= st.bit_words) return true;
  size_t new_words = st.bit_words ? st.bit_words : 1024;
  while (new_words < needed) new_words *= 2;
  if (!resize_bitset(&st.unowned_bits, st.bit_words, new_words)) return false;
  for (size_t i = 0; i < st.context_count; i++) {
    context_t *context = &st.contexts[i];
    if (context->bits && !resize_bitset(&context->bits, st.bit_words, new_words)) return false;
  }
  st.bit_words = new_words;
  return true;
}

/* ---- files ---------------------------------------------------------------- */

static bool has_suffix(const char *string, size_t length, const char *suffix) {
  size_t suffix_length = strlen(suffix);
  return length >= suffix_length && memcmp(string + length - suffix_length, suffix, suffix_length) == 0;
}

/* Whether an absolute path is under the repository root, outside the ignored paths, with
 * no dependency directory (vendor, node_modules, .bundle, gems) and no hidden directory
 * on its path below the root. */
static bool repository_path_p(const char *path, size_t length) {
  const char *root = RSTRING_PTR(st.root);
  size_t root_length = RSTRING_LEN(st.root);
  if (length <= root_length || memcmp(path, root, root_length) != 0) return false;

  for (long i = 0; i < RARRAY_LEN(st.ignored_paths); i++) {
    VALUE ignored = RARRAY_AREF(st.ignored_paths, i);
    size_t ignored_length = RSTRING_LEN(ignored);
    if (ignored_length > 0 && length >= ignored_length && memcmp(path, RSTRING_PTR(ignored), ignored_length) == 0) return false;
  }

  const char *part = path + root_length;
  const char *path_end = path + length;
  while (part < path_end) {
    const char *end = memchr(part, '/', (size_t)(path_end - part));
    size_t part_length = end ? (size_t)(end - part) : (size_t)(path_end - part);
    bool directory = end != NULL;
    if ((part_length == 6 && memcmp(part, "vendor", 6) == 0) ||
        (part_length == 12 && memcmp(part, "node_modules", 12) == 0) ||
        (part_length == 7 && memcmp(part, ".bundle", 7) == 0) ||
        (part_length == 4 && memcmp(part, "gems", 4) == 0)) {
      return false;
    }
    if (directory && part_length > 0 && part[0] == '.') return false;
    if (!end) break;
    part = end + 1;
  }
  return true;
}

/* Ruby stores the realpath it computed for a required or loaded file, and for the main
 * script, in the file's iseqs. Evals given a file name store none. */
static const char *stored_realpath(VALUE stored) {
  if (!RB_TYPE_P(stored, T_STRING)) return NULL;
  const char *pointer = RSTRING_PTR(stored);
  long length = RSTRING_LEN(stored);
  if (length < 1 || pointer[0] != '/' || memchr(pointer, 0, length) != NULL) return NULL;
  return StringValueCStr(stored);
}

/* The accuracy reference's file rule: a regular `.rb` file whose realpath is a repository
 * path. The realpath is the one Ruby stored in the file's iseq when there is one, which
 * saves a realpath(3) call per file. */
static long classify_path_uncached(VALUE path, VALUE stored) {
  const char *raw = RSTRING_PTR(path);
  long raw_length = RSTRING_LEN(path);
  if (memchr(raw, 0, raw_length) != NULL) return -1;
  if (!has_suffix(raw, raw_length, ".rb")) return -1;

  /* A copy, because what follows allocates, and a compacting collection may move the
   * string that holds the stored realpath. */
  const char *from_iseq = stored_realpath(stored);
  char *real = from_iseq ? strdup(from_iseq) : realpath(StringValueCStr(path), NULL);
  if (!real) return -1;

  long result = -1;
  struct stat file_stat;
  if (!repository_path_p(real, strlen(real))) goto done;
  if (stat(real, &file_stat) != 0 || !S_ISREG(file_stat.st_mode)) goto done;
  const char *relative = real + RSTRING_LEN(st.root);

  /* A start after a stop classifies paths again; the file keeps its entry. */
  VALUE relative_path = rb_obj_freeze(rb_utf8_str_new_cstr(relative));
  VALUE known = rb_hash_lookup2(st.files_by_path, relative_path, Qundef);
  if (known != Qundef) {
    result = FIX2LONG(known);
    goto done;
  }
  size_t file_capacity = st.file_capacity;
  if (!grow((void **)&st.files, &file_capacity, st.file_count + 1, sizeof(file_t))) goto done;
  st.file_capacity = file_capacity;
  file_t *file = &st.files[st.file_count];
  memset(file, 0, sizeof(*file));
  file->path = relative_path;
  result = (long)st.file_count++;
  rb_hash_aset(st.files_by_path, relative_path, LONG2FIX(result));

done:
  free(real);
  return result;
}

/* Whether the realpath Ruby stored for the code lies outside the root. Such code is never a
 * repository file, because classify_path_uncached requires the root as a prefix of that same
 * realpath; testing it first spares the cache, which hashes the path, for gems and the
 * standard library. It reads the string in place and never allocates, so the heap walk uses
 * it too. */
static bool stored_realpath_outside_root_p(VALUE stored) {
  if (!RB_TYPE_P(stored, T_STRING)) return false;
  const char *pointer = RSTRING_PTR(stored);
  long length = RSTRING_LEN(stored);
  if (length < 1 || pointer[0] != '/' || memchr(pointer, 0, (size_t)length) != NULL) return false;
  long root_length = RSTRING_LEN(st.root);
  return length <= root_length || memcmp(pointer, RSTRING_PTR(st.root), (size_t)root_length) != 0;
}

static long classify_path_with_stored(VALUE path, VALUE stored) {
  if (!RB_TYPE_P(path, T_STRING)) return -1;
  if (stored_realpath_outside_root_p(stored)) return -1;
  VALUE cached = rb_hash_lookup2(st.path_cache, path, Qundef);
  if (cached != Qundef) return cached == Qfalse ? -1 : FIX2LONG(cached);
  long file = classify_path_uncached(path, stored);
  rb_hash_aset(st.path_cache, rb_obj_freeze(rb_str_dup(path)), file < 0 ? Qfalse : LONG2FIX(file));
  return file;
}

static long classify_path(VALUE path) { return classify_path_with_stored(path, Qnil); }

static long classify_iseq_path(const rb_iseq_t *iseq) {
  return classify_path_with_stored(rb_iseq_path(iseq), rb_iseq_realpath(iseq));
}

/* The path object of the iseq classified last, and its file. Nested iseqs share their
 * file's path object, and a file's iseqs sit together in the heap, so in a run of
 * classifications the last answer usually holds and spares hashing the path. Kept on the
 * C stack, which pins the path object for the GC. */
typedef struct {
  VALUE pathobj;
  long file;
} last_path_t;

static VALUE iseq_pathobj(const rb_iseq_t *iseq) {
  const struct rb_iseq_constant_body *body = ISEQ_BODY(iseq);
  return body ? body->location.pathobj : Qundef;
}

static long classify_iseq_path_after(const rb_iseq_t *iseq, last_path_t *last) {
  VALUE pathobj = iseq_pathobj(iseq);
  if (pathobj != Qundef && pathobj == last->pathobj) return last->file;
  long file = classify_iseq_path(iseq);
  last->pathobj = pathobj;
  last->file = file;
  return file;
}

/* Initialiser code is a file's top-level iseq and the class and module bodies nested in
 * it through class and module bodies only. Rescue and ensure clauses, which Ruby compiles
 * into iseqs of their own, belong to the code around them. A class body inside a method,
 * a block or an eval string is ordinary code. Nesting comes from the iseq that holds a
 * child in an operand or its catch table: singleton class bodies have no parent_iseq. */
static bool initialiser_root_p(const rb_iseq_t *iseq) {
  const struct rb_iseq_constant_body *body = ISEQ_BODY(iseq);
  return body && (body->type == ISEQ_TYPE_TOP || body->type == ISEQ_TYPE_MAIN);
}

static bool initialiser_child_p(const rb_iseq_t *child, bool holder_initialiser) {
  const struct rb_iseq_constant_body *body = ISEQ_BODY(child);
  return holder_initialiser && body &&
         (body->type == ISEQ_TYPE_CLASS || body->type == ISEQ_TYPE_RESCUE || body->type == ISEQ_TYPE_ENSURE);
}

/* Iseqs waiting to be armed, each with whether it is initialiser code. */
typedef struct {
  const rb_iseq_t *iseq;
  bool initialiser;
} pending_iseq_t;

typedef struct {
  pending_iseq_t *items;
  size_t count;
  size_t capacity;
} pending_iseqs_t;

static void push_pending(pending_iseqs_t *pending, const rb_iseq_t *iseq, bool initialiser) {
  if (!grow((void **)&pending->items, &pending->capacity, pending->count + 1, sizeof(pending_iseq_t))) return;
  pending->items[pending->count].iseq = iseq;
  pending->items[pending->count].initialiser = initialiser;
  pending->count++;
}

/* Calls `callback` with every iseq that `iseq` holds in its catch table or an operand.
 * `original` is its instructions as instruction numbers. */
static void each_child(const rb_iseq_t *iseq, const VALUE *original, void (*callback)(const rb_iseq_t *, void *),
                       void *data) {
  const struct rb_iseq_constant_body *body = ISEQ_BODY(iseq);
  if (body->catch_table) {
    for (unsigned int i = 0; i < body->catch_table->size; i++) {
      const struct iseq_catch_table_entry *entry = UNALIGNED_MEMBER_PTR(body->catch_table, entries[i]);
      if (entry->iseq) callback(entry->iseq, data);
    }
  }
  for (unsigned int pos = 0; pos < body->iseq_size;) {
    VALUE insn = original[pos];
    const char *types = &rb_vm_insn_op_base[rb_vm_insn_op_offset[insn]];
    for (int j = 0; types[j]; j++) {
      const rb_iseq_t *child = (const rb_iseq_t *)original[pos + j + 1];
      if (types[j] == OPERAND_TYPE_ISEQ && child) callback(child, data);
    }
    pos += rb_vm_insn_len_info[insn];
  }
}

typedef struct {
  pending_iseqs_t *pending;
  bool holder_initialiser;
} child_push_t;

static void push_child(const rb_iseq_t *child, void *data) {
  child_push_t *push = (child_push_t *)data;
  push_pending(push->pending, child, initialiser_child_p(child, push->holder_initialiser));
}

/* ---- the trap event --------------------------------------------------------- */

#define TRAP_EVENT RUBY_EVENT_COVERAGE_BRANCH

/* Start modes; read_start_mode lists them. Without DIAG_LINE_COVERAGE_START the start is public-line
 * with its fallback; the other modes are diagnostics of a local build. */
typedef enum {
  START_FULL,
  START_RETURN,
  START_TRACE_SET_ALL,
  START_HOOK_ONLY,
  START_LOCAL_HOOKS,
  START_WALK_ONLY,
  START_PUBLIC_LINE,
  START_LAZY
} start_mode_t;
static start_mode_t start_mode = START_FULL;
/* The event the traps carry: the line event in the public-line mode. */
static rb_event_flag_t trap_event = TRAP_EVENT;
static inline bool public_line_p(void) { return start_mode == START_PUBLIC_LINE; }
/* Traps dispatched by a TracePoint enabled with target: on each armed tree. */
static inline bool local_traps_p(void) { return start_mode == START_LOCAL_HOOKS || start_mode == START_PUBLIC_LINE; }
/* The lazy start's deferred part ran. */
static bool lazy_armed = false;
/* "public-line-fallback": public-line until another hook could see the line events it adds, or
 * until it would enable a TracePoint while YJIT is on, then the global trap hook for the rest of
 * the process. */
static bool public_line_fallback = false;
static const char *fallback_reason = NULL;
static double fallback_seconds = 0;

/* The discovery of the code live at a start waits for a later trigger. */
static bool discovery_pending = false;
/* What the latest start did about that code: "pending", "none" (nothing to find), the trigger
 * that ran the discovery ("start", "compile", "context", "record" or "shared"), or "stopped"
 * when the collector stopped first. NULL before the first start. */
static const char *discovery_state = NULL;
/* DIAG_LINE_COVERAGE_DISCOVERY=start (diagnostic): the discovery runs at every start. */
static bool eager_discovery = false;
static void discover_loaded_code(const char *trigger);

/* Whether the iseq was compiled under Ruby's branch coverage. */
static bool branch_coverage_p(const rb_iseq_t *iseq) {
  VALUE coverage = ISEQ_COVERAGE(iseq);
  return RB_TYPE_P(coverage, T_ARRAY) && RARRAY_LEN(coverage) > COVERAGE_INDEX_BRANCHES &&
         RTEST(RARRAY_AREF(coverage, COVERAGE_INDEX_BRANCHES));
}

/* Ruby's branch hook reads ISEQ_PC2BRANCHINDEX(iseq)[pc] for every instruction that
 * carries RUBY_EVENT_COVERAGE_BRANCH and counts into that branch counter; the array only
 * reaches the last branch. Points every other pc at a counter added to the file's
 * counters, which Coverage.result never reports, since it reads counters through its
 * branch structure. Returns false when the structures are not the expected ones. */
static bool add_spare_branch_counter(const rb_iseq_t *iseq) {
  VALUE branches = RARRAY_AREF(ISEQ_COVERAGE(iseq), COVERAGE_INDEX_BRANCHES);
  if (!RB_TYPE_P(branches, T_ARRAY) || RARRAY_LEN(branches) < 2) return false;
  VALUE counters = RARRAY_AREF(branches, 1);
  VALUE indexes = ISEQ_PC2BRANCHINDEX(iseq);
  if (!RB_TYPE_P(counters, T_ARRAY) || !RB_TYPE_P(indexes, T_ARRAY)) return false;

  st_data_t spare;
  if (!st_lookup(st.spare_counters, (st_data_t)counters, &spare)) {
    size_t capacity = st.spare_counter_array_capacity;
    if (!grow((void **)&st.spare_counter_arrays, &capacity, st.spare_counter_array_count + 1, sizeof(VALUE))) {
      return false;
    }
    st.spare_counter_array_capacity = capacity;
    st.spare_counter_arrays[st.spare_counter_array_count++] = counters;
    spare = (st_data_t)RARRAY_LEN(counters);
    rb_ary_push(counters, INT2FIX(0));
    st_insert(st.spare_counters, (st_data_t)counters, spare);
  }
  VALUE spare_index = LONG2FIX((long)spare);
  long size = (long)ISEQ_BODY(iseq)->iseq_size;
  for (long pc = 0; pc < RARRAY_LEN(indexes) && pc < size; pc++) {
    if (NIL_P(RARRAY_AREF(indexes, pc))) RARRAY_ASET(indexes, pc, spare_index);
  }
  while (RARRAY_LEN(indexes) < size) rb_ary_push(indexes, spare_index);
  return true;
}

/* ---- arming --------------------------------------------------------------- */

/* The number of lines in a repository file as the accuracy reference counts them: its
 * newlines, plus one for text after the last newline. UINT32_MAX, which limits nothing,
 * when the file cannot be read. Allocates no Ruby object, since arm_tree must not. */
static uint32_t file_line_count(file_t *file) {
  if (file->line_count_known) return file->line_count;
  size_t root_length = (size_t)RSTRING_LEN(st.root);
  size_t path_length = (size_t)RSTRING_LEN(file->path);
  char *path = malloc(root_length + path_length + 1);
  if (!path) {
    st.stats.allocation_failures++;
    return UINT32_MAX;
  }
  memcpy(path, RSTRING_PTR(st.root), root_length);
  memcpy(path + root_length, RSTRING_PTR(file->path), path_length);
  path[root_length + path_length] = '\0';
  int fd = open(path, O_RDONLY | O_CLOEXEC);
  free(path);

  uint64_t lines = UINT32_MAX;
  if (fd >= 0) {
    char buffer[16384];
    uint64_t newlines = 0;
    bool open_line = false;
    for (;;) {
      ssize_t count = read(fd, buffer, sizeof(buffer));
      if (count < 0 && errno == EINTR) continue;
      if (count <= 0) {
        if (count == 0) lines = newlines + (open_line ? 1 : 0);
        break;
      }
      for (ssize_t i = 0; i < count; i++) newlines += buffer[i] == '\n';
      open_line = buffer[count - 1] != '\n';
    }
    close(fd);
  }
  file->line_count = lines < UINT32_MAX ? (uint32_t)lines : UINT32_MAX;
  file->line_count_known = true;
  return file->line_count;
}

static bool add_site(uint32_t pos, struct iseq_insn_info_entry *entry, uint32_t record, uint32_t line, uint8_t flags) {
  size_t capacity = st.site_capacity;
  if (!grow((void **)&st.sites, &capacity, st.site_count + 1, sizeof(site_t))) return false;
  st.site_capacity = capacity;
  size_t position_capacity = st.position_capacity;
  if (!grow((void **)&st.site_positions, &position_capacity, st.site_count + 1, sizeof(uint32_t))) return false;
  st.position_capacity = position_capacity;
  st.site_positions[st.site_count] = pos;
  site_t *site = &st.sites[st.site_count++];
  memset(site, 0, sizeof(*site));
  site->pos = pos;
  site->entry = entry;
  site->record = record;
  site->line = line;
  site->flags = flags;
  return true;
}

static void guard_iseq(iseq_record_t *record);

typedef struct {
  uint8_t *entry_point;
  long size;
  long base;
} case_targets_t;

static int mark_case_target(VALUE key, VALUE value, VALUE data) {
  case_targets_t *targets = (case_targets_t *)data;
  if (FIXNUM_P(value)) {
    long target = targets->base + FIX2LONG(value);
    if (target >= 0 && target < targets->size) targets->entry_point[target] = 1;
  }
  return ST_CONTINUE;
}

/* Marks the instructions control can reach other than by falling through from the
 * previous one: pc 0, optional-argument entries, catch table continuations, and the
 * targets of jumps, branches and case dispatch. */
static void mark_entry_points(const struct rb_iseq_constant_body *body, const VALUE *original, uint8_t *entry_point) {
  long size = (long)body->iseq_size;
  entry_point[0] = 1;
  if (body->param.flags.has_opt) {
    for (int i = 0; i <= body->param.opt_num; i++) {
      long pc = (long)body->param.opt_table[i];
      if (pc >= 0 && pc < size) entry_point[pc] = 1;
    }
  }
  if (body->catch_table) {
    for (unsigned int i = 0; i < body->catch_table->size; i++) {
      long cont = (long)UNALIGNED_MEMBER_PTR(body->catch_table, entries[i])->cont;
      if (cont < size) entry_point[cont] = 1;
    }
  }
  for (long pos = 0; pos < size;) {
    VALUE insn = original[pos];
    long length = rb_vm_insn_len_info[insn];
    const char *types = &rb_vm_insn_op_base[rb_vm_insn_op_offset[insn]];
    for (int j = 0; types[j]; j++) {
      VALUE operand = original[pos + j + 1];
      if (types[j] == OPERAND_TYPE_OFFSET) {
        long target = pos + length + (long)(SIGNED_VALUE)operand;
        if (target >= 0 && target < size) entry_point[target] = 1;
      } else if (types[j] == OPERAND_TYPE_CDHASH && RB_TYPE_P(operand, T_HASH)) {
        case_targets_t targets = {entry_point, size, pos + length};
        rb_hash_foreach(operand, mark_case_target, (VALUE)&targets);
      }
    }
    pos += length;
  }
}

/* Finds the sites of `iseq`, registers them, and arms them. Pushes the child iseqs onto
 * `nested` when given. */
static void arm_iseq(const rb_iseq_t *iseq, long file, bool initialiser, pending_iseqs_t *nested) {
  struct rb_iseq_constant_body *body = (struct rb_iseq_constant_body *)ISEQ_BODY(iseq);
  st.stats.iseqs_scanned++;
  if (!body || body->iseq_size == 0 || !ISEQ_EXECUTABLE_P(iseq)) return;

  bool had_original = ISEQ_ORIGINAL_ISEQ(iseq) != NULL;
  VALUE *original = rb_iseq_original_iseq(iseq);

  if (nested) {
    child_push_t push = {nested, initialiser};
    each_child(iseq, original, push_child, &push);
  }

  if (file < 0 || map_find(iseq)) goto done;

  unsigned int entry_count = body->insns_info.size;
  struct iseq_insn_info_entry *entries = (struct iseq_insn_info_entry *)body->insns_info.body;
  if (entry_count == 0 || !entries) goto done;

  /* A script without code, such as an empty file, compiles to instructions without
   * events, and no line of it runs, so it gets no sites. Other iseqs without events keep
   * theirs: before Ruby 3.3, an empty rescue clause has no events, yet its line runs. */
  if (body->type == ISEQ_TYPE_TOP || body->type == ISEQ_TYPE_MAIN || body->type == ISEQ_TYPE_EVAL) {
    bool has_events = false;
    for (unsigned int k = 0; k < entry_count && !has_events; k++) has_events = entries[k].events != 0;
    if (!has_events) goto done;
  }

  if (trap_event == RUBY_EVENT_COVERAGE_BRANCH && branch_coverage_p(iseq) && !add_spare_branch_counter(iseq)) {
    st.stats.iseqs_skipped++;
    goto done;
  }
  uint8_t base_flags = SITE_ARMED | (initialiser ? SITE_INIT : 0);

  unsigned int size = body->iseq_size;
  int *lines = malloc(entry_count * sizeof(int));
  uint8_t *entry_point = calloc(size, 1);
  VALUE *before = malloc(size * sizeof(VALUE));
  if (!lines || !entry_point || !before) {
    st.stats.allocation_failures++;
    free(lines);
    free(entry_point);
    free(before);
    goto done;
  }
  mark_entry_points(body, original, entry_point);

  /* Eval code given a repository file's name can claim lines past that file's end, which
   * the accuracy definition drops: they get no site. Code that Ruby compiled from the file
   * has a stored realpath, and its lines are the file's. */
  uint32_t last_line = stored_realpath(rb_iseq_realpath(iseq)) ? UINT32_MAX : file_line_count(&st.files[file]);

  /* rb_iseq_line_no(iseq, pos) returns the line of the entry covering pos; numbering
   * the entries first turns it into the entry lookup, whatever the table encoding. No
   * Ruby code runs while the numbers are swapped. */
  for (unsigned int k = 0; k < entry_count; k++) {
    lines[k] = entries[k].line_no;
    entries[k].line_no = (int)k + 1;
  }

  VALUE *encoded = (VALUE *)body->iseq_encoded;
  size_t first = st.site_count;
  int previous_line = 0;
  for (unsigned int pos = 0; pos < size;) {
    VALUE insn = original[pos];
    unsigned int k = rb_iseq_line_no(iseq, pos);
    int line = 0;
    if (k >= 1 && k <= entry_count) {
      line = lines[k - 1];
      if (entries[k - 1].events == 0) plain_learn(insn, encoded[pos]);
    }
    if (line > 0 && (uint32_t)line <= last_line && insn < INSN_TABLE_SIZE && (line != previous_line || entry_point[pos])) {
      if (!add_site(pos, &entries[k - 1], (uint32_t)st.record_count, (uint32_t)line, base_flags)) break;
      st.sites[st.site_count - 1].insn = (uint16_t)insn;
    }
    previous_line = line;
    pos += rb_vm_insn_len_info[insn];
  }
  for (unsigned int k = 0; k < entry_count; k++) entries[k].line_no = lines[k];
  free(lines);
  free(entry_point);

  size_t count = st.site_count - first;
  size_t record_capacity = st.record_capacity;
  if (count == 0 || !ensure_bit_capacity(st.site_count) ||
      !grow((void **)&st.records, &record_capacity, st.record_count + 1, sizeof(iseq_record_t))) {
    st.site_count = first;
    free(before);
    goto done;
  }
  st.record_capacity = record_capacity;

  for (size_t i = first; i < st.site_count; i++) {
    site_t *site = &st.sites[i];
    site->slot = &encoded[site->pos];
    site->plain = *site->slot;
    if (i > first && st.sites[i - 1].entry == site->entry) st.stats.entry_aliases++;
    if (site->entry->events & trap_event) site->flags |= SITE_SHARED;
  }
  for (size_t i = first; i < st.site_count; i++) {
    site_t *site = &st.sites[i];
    if (site->flags & SITE_SHARED) continue;
    site->entry->events |= trap_event;
    site->flags |= SITE_ENTRY_FLAGGED;
  }

  /* Let the VM switch the flagged instructions to their trace variants. It keeps every
   * instruction that is already traced, and traces every instruction a flagged entry
   * covers, which can include instructions that are not sites: those are put back. */
  memcpy(before, encoded, size * sizeof(VALUE));
  rb_iseq_t *mutable_iseq = (rb_iseq_t *)iseq;
  rb_event_flag_t global_events = mutable_iseq->aux.exec.global_trace_events;
  mutable_iseq->aux.exec.global_trace_events = 0;
  rb_iseq_trace_set(iseq, global_events | trap_event);
  /* Line traps are dispatched by the targeted TracePoint, not by a global hook. */
  if (public_line_p()) mutable_iseq->aux.exec.global_trace_events = global_events;
  size_t next_site = first;
  for (unsigned int pos = 0; pos < size;) {
    if (next_site < st.site_count && st.sites[next_site].pos == pos) {
      next_site++;
    } else if (encoded[pos] != before[pos]) {
      encoded[pos] = before[pos];
    }
    pos += rb_vm_insn_len_info[original[pos]];
  }
  free(before);

  for (size_t i = first; i < st.site_count; i++) {
    site_t *site = &st.sites[i];
    site->trace = *site->slot;
    if (site->trace != site->plain) {
      plain_learn(site->insn, site->plain);
    } else if (!plain_for(site, &site->plain)) {
      site->flags |= SITE_PLAIN_UNKNOWN;
    }
  }

  iseq_record_t *record = &st.records[st.record_count];
  memset(record, 0, sizeof(*record));
  record->iseq = iseq;
  record->file = (uint32_t)file;
  record->first_site = (uint32_t)first;
  record->site_count = (uint32_t)count;
  if (!map_put(record, (uint32_t)st.record_count)) {
    /* Leave the instructions armed but unknown to the hook; it ignores them. */
    st.site_count = first;
    goto done;
  }
  st.record_count++;
  st.stats.iseqs_armed++;
  if (st.yjit_guarded) guard_iseq(record);
  /* Enabling a TracePoint for a target decodes each iseq of the tree, unless it is decoded
   * already, and keeps the result; attach_local_trap reads it, then frees it. */
  if (local_traps_p() && !had_original) {
    record->original_kept = true;
    return;
  }

done:
  if (!had_original) ISEQ_ORIGINAL_ISEQ_CLEAR(iseq);
}

/* Arms an iseq of file `top_file` and everything nested in it. */
static void arm_tree(const rb_iseq_t *top, long top_file) {
  if (top_file < 0) return; /* nested code shares its parent's file */
  pending_iseqs_t pending = {0};
  last_path_t last = {iseq_pathobj(top), top_file};
  push_pending(&pending, top, initialiser_root_p(top));
  while (pending.count > 0) {
    pending_iseq_t next = pending.items[--pending.count];
    if (map_find(next.iseq)) continue;
    long file = classify_iseq_path_after(next.iseq, &last);
    if (file < 0) continue;
    arm_iseq(next.iseq, file, next.initialiser, &pending);
  }
  free(pending.items);
}

/* ---- the hook ------------------------------------------------------------- */

static context_t *context_by_serial(long serial) {
  for (size_t i = 0; i < st.context_count; i++) {
    if (st.contexts[i].serial == serial) return &st.contexts[i];
  }
  return NULL;
}

static inline context_t *context_for(const rb_execution_context_t *ec) {
  VALUE storage = ec->storage;
  if (!RB_TYPE_P(storage, T_HASH)) return NULL;
  VALUE token = rb_hash_lookup2(storage, st.context_key, Qnil);
  if (!FIXNUM_P(token)) return NULL;
  context_t *context = context_by_serial(FIX2LONG(token));
  return context && context->open ? context : NULL;
}

/* The events targeted TracePoints enabled on the iseq. */
static rb_event_flag_t local_hook_events(const rb_iseq_t *iseq) {
#if RUBY_API_VERSION_MAJOR >= 4
  /* Ruby 4 keeps an iseq's targeted hooks per ractor, behind a function libruby does
   * not export: assume they need every event. */
  return iseq->aux.exec.local_hooks_cnt ? RUBY_EVENT_TRACEPOINT_ALL : 0;
#else
  return iseq->aux.exec.local_hooks ? iseq->aux.exec.local_hooks->events : 0;
#endif
}

/* Restores the untraced instruction unless the VM may still dispatch an event there. The
 * test is Ruby's own when it clears an event flag: once an event has been enabled, Ruby
 * relies on the instructions that carry it staying traced. The trap event does not count:
 * in the entry of a site that is not shared it is ours, and it stays set while another
 * site of the same entry is armed. */
static void untrace_if_unneeded(site_t *site, const rb_iseq_t *iseq) {
  if ((site->flags & SITE_GUARD) || *site->slot != site->trace) return;
  rb_event_flag_t needed = iseq->aux.exec.global_trace_events | local_hook_events(iseq);
  if (public_line_p()) {
    /* The targeted TracePoint is the collector's; a global line hook still needs the line event. */
    needed = iseq->aux.exec.global_trace_events | (local_hook_events(iseq) & ~trap_event);
    if (site->entry->events & needed) return;
  } else if (site->entry->events & needed & ~trap_event) {
    return;
  }
  if (site->flags & SITE_PLAIN_UNKNOWN) {
    if (!plain_for(site, &site->plain)) return;
    site->flags &= ~SITE_PLAIN_UNKNOWN;
  }
  *site->slot = site->plain;
}

/* Whether another site of the same insn-info entry is armed. Sites of one entry are
 * adjacent: entries cover consecutive instructions, sites are ordered by position, and
 * the sites of other iseqs point into other tables. */
static bool entry_armed_elsewhere(const site_t *site) {
  size_t index = (size_t)(site - st.sites);
  for (size_t i = index; i > 0 && st.sites[i - 1].entry == site->entry; i--) {
    if (st.sites[i - 1].flags & SITE_ARMED) return true;
  }
  for (size_t i = index + 1; i < st.site_count && st.sites[i].entry == site->entry; i++) {
    if (st.sites[i].flags & SITE_ARMED) return true;
  }
  return false;
}

/* Returns whether the site was armed. A shared site stays traced for Ruby's Coverage;
 * the hook ignores it until it is armed again. */
static bool disarm(site_t *site, const rb_iseq_t *iseq) {
  if (!(site->flags & SITE_ARMED)) return false;
  site->flags &= ~SITE_ARMED;
  st.stats.disarms++;
  if (site->flags & SITE_SHARED) {
    if (public_line_p()) untrace_if_unneeded(site, iseq);
    return true;
  }
  if (site->flags & SITE_ENTRY_FLAGGED) {
    if (!entry_armed_elsewhere(site)) site->entry->events &= ~trap_event;
    site->flags &= ~SITE_ENTRY_FLAGGED;
  }
  untrace_if_unneeded(site, iseq);
  return true;
}

static void arm(site_t *site) {
  if (site->flags & SITE_ARMED) return;
  site->flags |= SITE_ARMED;
  if (site->flags & SITE_SHARED) {
    if (public_line_p()) *site->slot = site->trace;
    return;
  }
  if (!(site->flags & SITE_ENTRY_FLAGGED)) {
    site->entry->events |= trap_event;
    site->flags |= SITE_ENTRY_FLAGGED;
  }
  *site->slot = site->trace;
}

/* Sites of one iseq are ordered by position. */
static long find_site_between(uint32_t first_site, uint32_t site_count, uint32_t pos) {
  long low = first_site, high = (long)first_site + site_count - 1;
  while (low <= high) {
    long middle = (low + high) >> 1;
    uint32_t current = st.site_positions[middle];
    if (current == pos) return middle;
    if (current < pos) {
      low = middle + 1;
    } else {
      high = middle - 1;
    }
  }
  return -1;
}

static long find_site(const iseq_record_t *record, uint32_t pos) {
  return find_site_between(record->first_site, record->site_count, pos);
}

/* Tries the site after the iseq's last trap first. */
static long find_trapped_site(const armed_iseq_t *armed, uint32_t pos) {
  uint32_t next = armed->last_site + 1;
  if (next >= armed->first_site && next < armed->first_site + armed->site_count && st.site_positions[next] == pos) {
    return next;
  }
  return find_site_between(armed->first_site, armed->site_count, pos);
}

/* ---- YJIT ------------------------------------------------------------------- */

/* YJIT compiles from the instruction where the interpreter enters an iseq and stops at
 * the first trace instruction, which it cannot compile. A trace instruction at every
 * such pc keeps the iseq interpreted, where re-armed traps take effect. The entries are
 * pc 0, each optional-argument entry, and each catch table continuation. Guarding again
 * rewrites the same pcs. */
static void guard_iseq(iseq_record_t *record) {
  const rb_iseq_t *iseq = record->iseq;
  const struct rb_iseq_constant_body *body = ISEQ_BODY(iseq);
  unsigned int entry_count = body->insns_info.size;
  struct iseq_insn_info_entry *entries = (struct iseq_insn_info_entry *)body->insns_info.body;
  if (entry_count == 0 || !entries) return;

  size_t opt_count = body->param.flags.has_opt ? (size_t)body->param.opt_num + 1 : 0;
  size_t catch_count = body->catch_table ? body->catch_table->size : 0;
  size_t pc_count = 0;
  unsigned int size = body->iseq_size;
  unsigned int *pcs = malloc((1 + opt_count + catch_count) * sizeof(unsigned int));
  int *lines = malloc(entry_count * sizeof(int));
  bool *flagged = calloc(entry_count, sizeof(bool));
  uint8_t *guard_pc = calloc(size, 1);
  VALUE *before = malloc(size * sizeof(VALUE));
  if (!pcs || !lines || !flagged || !guard_pc || !before) {
    st.stats.allocation_failures++;
    goto done;
  }
  pcs[pc_count++] = 0;
  for (size_t i = 0; i < opt_count; i++) pcs[pc_count++] = (unsigned int)body->param.opt_table[i];
  for (size_t i = 0; i < catch_count; i++) {
    unsigned int cont = UNALIGNED_MEMBER_PTR(body->catch_table, entries[i])->cont;
    if (cont < body->iseq_size) pcs[pc_count++] = cont;
  }

  for (unsigned int k = 0; k < entry_count; k++) {
    lines[k] = entries[k].line_no;
    entries[k].line_no = (int)k + 1;
  }
  bool retrace = false;
  for (size_t i = 0; i < pc_count; i++) {
    unsigned int pc = pcs[i];
    guard_pc[pc] = 1;
    long site_index = find_site(record, pc);
    if (site_index >= 0) {
      site_t *site = &st.sites[site_index];
      site->flags |= SITE_GUARD;
      *site->slot = site->trace;
      continue;
    }
    /* Not a site: let the VM trace it through a passing event flag. */
    unsigned int k = rb_iseq_line_no(iseq, pc);
    if (k < 1 || k > entry_count) continue;
    if (!(entries[k - 1].events & trap_event)) {
      entries[k - 1].events |= trap_event;
      flagged[k - 1] = true;
    }
    retrace = true;
  }
  for (unsigned int k = 0; k < entry_count; k++) entries[k].line_no = lines[k];

  VALUE *encoded = (VALUE *)body->iseq_encoded;
  if (retrace) {
    memcpy(before, encoded, size * sizeof(VALUE));
    rb_iseq_t *mutable_iseq = (rb_iseq_t *)iseq;
    rb_event_flag_t global_events = mutable_iseq->aux.exec.global_trace_events;
    mutable_iseq->aux.exec.global_trace_events = 0;
    rb_iseq_trace_set(iseq, global_events | trap_event);
    if (public_line_p()) mutable_iseq->aux.exec.global_trace_events = global_events;
    for (unsigned int k = 0; k < entry_count; k++) {
      if (flagged[k]) entries[k].events &= ~trap_event;
    }
    /* The VM traced every instruction of each entry that carries the trap event, armed
     * sites' entries included: only the guards keep the change. */
    bool had_original = ISEQ_ORIGINAL_ISEQ(iseq) != NULL;
    VALUE *original = rb_iseq_original_iseq(iseq);
    for (unsigned int pos = 0; pos < size;) {
      if (!guard_pc[pos] && encoded[pos] != before[pos]) encoded[pos] = before[pos];
      pos += rb_vm_insn_len_info[original[pos]];
    }
    if (!had_original) ISEQ_ORIGINAL_ISEQ_CLEAR(iseq);
  }

  if (record->guard_count == 0) {
    size_t capacity = st.guard_capacity;
    if (!grow((void **)&st.guards, &capacity, st.guard_count + pc_count, sizeof(guard_t))) goto done;
    st.guard_capacity = capacity;
    record->first_guard = (uint32_t)st.guard_count;
    record->guard_count = (uint32_t)pc_count;
    st.guard_count += pc_count;
  }
  /* What each pc holds now, to notice when Ruby untraces it. */
  for (size_t i = 0; i < pc_count && i < record->guard_count; i++) {
    guard_t *guard = &st.guards[record->first_guard + i];
    guard->slot = &encoded[pcs[i]];
    guard->value = encoded[pcs[i]];
  }

done:
  free(pcs);
  free(lines);
  free(flagged);
  free(guard_pc);
  free(before);
}

static void invalidate_yjit_code(void) {
  if (!yjit_invalidate_all) return;
  yjit_invalidate_all();
  st.stats.yjit_invalidations++;
}

static void enable_yjit_guards(void) {
  for (size_t i = 0; i < st.record_count; i++) guard_iseq(&st.records[i]);
  st.yjit_guarded = true;
  /* Drops what YJIT compiled before the guards. */
  invalidate_yjit_code();
}

/* Removing a targeted TracePoint makes Ruby recompute the iseq's trace instructions,
 * which untraces guards at pcs whose events it no longer needs; YJIT may have compiled
 * the iseq since. Returns whether the guards had to be restored. */
static bool repair_guards(iseq_record_t *record) {
  if (record->guards_checked == st.next_serial) return false;
  record->guards_checked = st.next_serial;
  for (uint32_t i = 0; i < record->guard_count; i++) {
    const guard_t *guard = &st.guards[record->first_guard + i];
    if (*guard->slot != guard->value) {
      guard_iseq(record);
      st.stats.guard_repairs++;
      return true;
    }
  }
  return false;
}

/* ---- the trap ----------------------------------------------------------------- */

static void on_trap(const rb_trace_arg_t *trace_arg) {
  st.stats.hook_calls++;
  const rb_control_frame_t *cfp = trace_arg->cfp;
  const rb_iseq_t *iseq = cfp->iseq;
  armed_iseq_t *armed;
  if (iseq == st.cached_iseq) {
    armed = st.cached_entry;
  } else {
    armed = map_find(iseq);
    st.cached_iseq = iseq;
    st.cached_entry = armed;
  }
  if (!armed) {
    st.stats.foreign_calls++;
    return;
  }
  /* The VM advanced pc past the instruction before calling hooks. */
  long pos = (long)(cfp->pc - ISEQ_BODY(iseq)->iseq_encoded) - 1;
  long site_index = find_trapped_site(armed, (uint32_t)pos);
  if (site_index < 0) {
    st.stats.foreign_calls++;
    return;
  }
  armed->last_site = (uint32_t)site_index;
  site_t *site = &st.sites[site_index];
  if (!(site->flags & SITE_ARMED)) {
    st.stats.idle_calls++;
    /* Ruby traces it again when it recomputes the iseq's trace instructions. */
    if (!(site->flags & SITE_SHARED) || public_line_p()) untrace_if_unneeded(site, iseq);
    return;
  }
  st.stats.traps++;

  if (site->flags & SITE_INIT) {
    st.stats.init_traps++;
    if (!(site->flags & SITE_INIT_SEEN)) {
      site->flags |= SITE_INIT_SEEN;
      line_bitmap_set(&site_file(site)->init_lines, site->line);
    }
    disarm(site, iseq);
    return;
  }

  uint32_t id = (uint32_t)site_index;
  context_t *context = context_for(trace_arg->ec);
  if (context) {
    if (!bit_test_and_set(context->bits, id)) {
      if (!grow((void **)&context->hits, &context->hit_capacity, context->hit_count + 1, sizeof(hit_t))) {
        /* Stays armed, so the next execution tries again. */
        bit_clear(context->bits, id);
        return;
      }
      context->hits[context->hit_count++] = (hit_t){id, armed->file, site->line};
    }
  } else {
    st.stats.unowned_traps++;
    if (!bit_test_and_set(st.unowned_bits, id) && !id_vector_push(&st.unowned_hits, id)) {
      bit_clear(st.unowned_bits, id);
      return;
    }
  }

  for (size_t i = 0; i < st.open_count; i++) {
    if (!bit_test(st.contexts[st.open_contexts[i]].bits, id)) {
      st.stats.kept_armed++;
      return;
    }
  }
  if (disarm(site, iseq) && !(site->flags & SITE_DIRTY)) {
    site->flags |= SITE_DIRTY;
    id_vector_push(&st.dirty, id);
  }
}

/* ---- start modes ------------------------------------------------------------ */

/* DIAG_LINE_COVERAGE_START selects what a start does, to split its cost; unset, the start is
 * "public-line-fallback", which needs no variable:
 *   "full": the full start, with traps dispatched by the global trap hook;
 *   "return": nothing, which leaves loading the library and the Ruby side of the start;
 *   "trace-set-all": rb_iseq_trace_set_all(TRAP_EVENT) and nothing else: the VM's walk of the
 *     heap and its trace pass over every live iseq, which the first global hook for an iseq
 *     event runs, without the VM's flag of enabled events;
 *   "hook-only": adds and removes a global hook for the trap event, which also sets that
 *     flag, so the VM gives every iseq compiled afterwards a trace pass too;
 *   "local-hooks": the full start without the global trap hook: a TracePoint enabled with
 *     target: on each armed tree dispatches its traps;
 *   "walk-only": the walk over the object space that rb_iseq_trace_set_all does, with its
 *     per-object type checks and without its trace pass;
 *   "public-line": as local-hooks with the line event as the trap event, which the VM
 *     dispatches to targeted TracePoints on every Ruby version; no global hook for an iseq
 *     event is ever added;
 *   "public-line-fallback": public-line until another hook could see the line events it adds:
 *     a global line or thread hook at the start, a context open, a compile or a trap, or another
 *     targeted hook on a trapped iseq; then the full start's global trap hook for the rest of the
 *     process;
 *   "lazy": the full start waits for the first compile of a repository file, or runs at the
 *     start when a repository file is in $LOADED_FEATURES. Until then only the compile hook is
 *     installed, and it sets no iseq flag. Code that loaded before the start otherwise, such
 *     as a string evaluated with a repository path, is not seen.
 * LineCollector.diag_set_trap_flag, the early arm, adds and removes a global hook for the trap
 * event, which sets the VM's flag of enabled iseq events while the heap is small.
 * DIAG_LINE_COVERAGE_START_LOG names a file that gets lines about each process image: its
 * start, the code live at the start, its first repository compile, and the walk counts. */
static const char *const start_mode_names[] = {"full",        "return",      "trace-set-all", "hook-only",
                                               "local-hooks", "walk-only",   "public-line",   "lazy"};
static bool start_mode_read = false;
/* [iseqw, TracePoint] pairs; the TracePoints stay enabled for the process, as the records stay */
static VALUE local_trap_points = Qnil;
static ID id_enable;
static VALUE sym_target;

static struct {
  unsigned long points;
  unsigned long failures;
  unsigned long put_back;
} local_trap_stats;

/* Tells the images of one pid apart: exec keeps the pid. */
static unsigned long long image_token;

static void read_start_mode(void) {
  if (start_mode_read) return;
  start_mode_read = true;
  struct timespec now;
  clock_gettime(CLOCK_MONOTONIC, &now);
  image_token = (unsigned long long)now.tv_sec * 1000000000ULL + (unsigned long long)now.tv_nsec;
  const char *discovery = getenv("DIAG_LINE_COVERAGE_DISCOVERY");
  eager_discovery = discovery && strcmp(discovery, "start") == 0;
  const char *value = getenv("DIAG_LINE_COVERAGE_START");
  if (!value || !*value) value = "public-line-fallback";
  for (size_t i = 0; i < sizeof(start_mode_names) / sizeof(start_mode_names[0]); i++) {
    if (strcmp(value, start_mode_names[i]) == 0) start_mode = (start_mode_t)i;
  }
  if (strcmp(value, "public-line-fallback") == 0) {
    start_mode = START_PUBLIC_LINE;
    public_line_fallback = true;
  }
  if (start_mode == START_PUBLIC_LINE) trap_event = RUBY_EVENT_LINE;
}

/* Appends "<pid> <image token> <message>" to DIAG_LINE_COVERAGE_START_LOG. */
static void diag_log(const char *format, ...) __attribute__((format(printf, 1, 2)));
static void diag_log(const char *format, ...) {
  read_start_mode();
  const char *path = getenv("DIAG_LINE_COVERAGE_START_LOG");
  if (!path || !*path) return;
  char line[1024];
  int prefix = snprintf(line, sizeof(line), "%ld %llx ", (long)getpid(), image_token);
  if (prefix < 0 || (size_t)prefix >= sizeof(line) - 2) return;
  size_t room = sizeof(line) - (size_t)prefix - 1; /* one byte stays for the newline */
  va_list arguments;
  va_start(arguments, format);
  int body = vsnprintf(line + prefix, room, format, arguments);
  va_end(arguments);
  if (body < 0) return;
  size_t length = (size_t)prefix + ((size_t)body < room ? (size_t)body : room - 1);
  line[length++] = '\n';
  int fd = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0666);
  if (fd < 0) return;
  if (write(fd, line, length) != (ssize_t)length) {
    /* a lost line shows as a missing record */
  }
  close(fd);
}

static void log_start_mode(void) {
  VALUE script = rb_gv_get("$0");
  diag_log("start %s%s ppid=%ld argv0=%s", start_mode_names[start_mode], public_line_fallback ? "-fallback" : "",
           (long)getppid(),
           RB_TYPE_P(script, T_STRING) && !memchr(RSTRING_PTR(script), 0, (size_t)RSTRING_LEN(script))
               ? StringValueCStr(script)
               : "?");
}

static bool repository_compile_logged = false;

static void note_repository_compile(const rb_iseq_t *iseq) {
  if (repository_compile_logged) return;
  repository_compile_logged = true;
  VALUE path = rb_iseq_path(iseq);
  /* classify_path accepted it, so it is a string without a NUL byte */
  diag_log("first-repo-compile %s", StringValueCStr(path));
}

typedef struct {
  unsigned long objects;
  unsigned long iseqs;
  unsigned long callcaches;
} heap_counts_t;

/* The per-object checks of the VM's trace_set_i, without their effects. */
static int count_heap(void *start, void *end, size_t stride, void *data) {
  heap_counts_t *counts = (heap_counts_t *)data;
  for (VALUE v = (VALUE)start; v != (VALUE)end; v += stride) {
    counts->objects++;
    if (RBASIC(v)->flags == 0 || BUILTIN_TYPE(v) != T_IMEMO) continue;
    if (imemo_type(v) == imemo_iseq) {
      counts->iseqs++;
    } else if (imemo_type(v) == imemo_callcache) {
      counts->callcaches++;
    }
  }
  return 0;
}

static void arm_lazily(const char *trigger);

static void on_diag_noop(VALUE data, const rb_trace_arg_t *trace_arg) {}

static void check_line_observers(const rb_trace_arg_t *trace_arg, VALUE own);

static void on_local_trap(VALUE tracepoint, void *data) {
  rb_trace_arg_t *trace_arg = rb_tracearg_from_tracepoint(tracepoint);
  /* After the exit handlers Ruby removes every global hook, the compile hook and the global trap
   * hook included, but keeps targeted ones. What runs later, such as the ensure clauses of the
   * threads Ruby then ends, is recorded on neither route. */
  if (st.compile_hook_installed && !(rb_ec_ractor_hooks(trace_arg->ec)->events & RUBY_EVENT_SCRIPT_COMPILED)) return;
  on_trap(trace_arg);
  if (public_line_fallback && public_line_p()) check_line_observers(trace_arg, tracepoint);
}

static VALUE enable_for_target(VALUE pair) {
  VALUE options = rb_hash_new();
  rb_hash_aset(options, sym_target, RARRAY_AREF(pair, 0));
  return rb_funcallv_kw(RARRAY_AREF(pair, 1), id_enable, 1, &options, RB_PASS_KEYWORDS);
}

static void free_kept_original(iseq_record_t *record) {
  if (!record->original_kept) return;
  ISEQ_ORIGINAL_ISEQ_CLEAR(record->iseq);
  record->original_kept = false;
}

static void switch_to_global_trap(const char *reason);

/* Enables a TracePoint for the trap event on `top` and everything nested in it, once arm_tree
 * armed the records from `first_record` on. Ruby traces every instruction that a flagged
 * entry covers; the ones that are not sites are put back, as arm_iseq does. */
static void attach_local_trap(const rb_iseq_t *top, size_t first_record) {
  if (first_record >= st.record_count) return;
  if (public_line_fallback && public_line_p() && yjit_enabled()) switch_to_global_trap("YJIT on at a new tree");
  if (!local_traps_p()) {
    /* The global trap hook dispatches these records. When the switch above armed them, this
     * frees the decoded instructions that arm_iseq kept for the TracePoint. */
    for (size_t r = first_record; r < st.record_count; r++) free_kept_original(&st.records[r]);
    return;
  }
  size_t count = st.record_count - first_record;
  VALUE **before = calloc(count, sizeof(VALUE *));
  if (!before) {
    st.stats.allocation_failures++;
    for (size_t r = first_record; r < st.record_count; r++) free_kept_original(&st.records[r]);
    return;
  }
  for (size_t r = 0; r < count; r++) {
    const struct rb_iseq_constant_body *body = ISEQ_BODY(st.records[first_record + r].iseq);
    before[r] = malloc(body->iseq_size * sizeof(VALUE));
    if (before[r]) memcpy(before[r], body->iseq_encoded, body->iseq_size * sizeof(VALUE));
  }

  VALUE pair = rb_assoc_new(rb_iseqw_new(top), rb_tracepoint_new(Qnil, trap_event, on_local_trap, NULL));
  int state = 0;
  rb_protect(enable_for_target, pair, &state);
  bool failed = state != 0;
  if (failed) {
    rb_set_errinfo(Qnil);
    local_trap_stats.failures++;
  } else {
    rb_ary_push(local_trap_points, pair);
    local_trap_stats.points++;
  }

  for (size_t r = 0; r < count; r++) {
    iseq_record_t *record = &st.records[first_record + r];
    const struct rb_iseq_constant_body *body = ISEQ_BODY(record->iseq);
    VALUE *encoded = (VALUE *)body->iseq_encoded;
    if (before[r]) {
      /* Opcodes only: making the TracePoint allocates, and a compacting collection then updates
       * the operands that point to objects it moved. */
      bool had_original = ISEQ_ORIGINAL_ISEQ(record->iseq) != NULL;
      VALUE *original = rb_iseq_original_iseq(record->iseq);
      for (unsigned int pos = 0; pos < body->iseq_size; pos += rb_vm_insn_len_info[original[pos]]) {
        if (encoded[pos] != before[r][pos] && find_site(record, pos) < 0) {
          encoded[pos] = before[r][pos];
          local_trap_stats.put_back++;
        }
      }
      if (!had_original) ISEQ_ORIGINAL_ISEQ_CLEAR(record->iseq);
    }
    free_kept_original(record);
    free(before[r]);
  }
  free(before);
  /* Nothing receives these traps, and a stamped line event would only show to other hooks. */
  if (failed && public_line_p()) {
    for (size_t r = first_record; r < st.record_count; r++) {
      const iseq_record_t *record = &st.records[r];
      for (uint32_t i = 0; i < record->site_count; i++) disarm(&st.sites[record->first_site + i], record->iseq);
    }
  }
}

static bool observer_hook_p(const rb_execution_context_t *ec);

static void on_script_compiled(VALUE data, const rb_trace_arg_t *trace_arg) {
  /* What the collector compiles itself never runs. */
  if (st.crediting_loaded_files) return;
  if (public_line_fallback && public_line_p() && observer_hook_p(trace_arg->ec)) {
    switch_to_global_trap("global line or thread hook at a compile");
  }
  VALUE compiled = trace_arg->data;
  if (RB_TYPE_P(compiled, T_ARRAY)) compiled = RARRAY_AREF(compiled, 1);
  if (!RB_TYPE_P(compiled, T_IMEMO) || imemo_type(compiled) != imemo_iseq) return;
  const rb_iseq_t *iseq = (const rb_iseq_t *)compiled;
  /* A collection in progress still advances when Ruby allocates an object, and it may
   * compact, which would move the iseqs that arm_tree holds as raw pointers. Classifying
   * the path first, with the GC on, leaves arm_tree nothing to allocate: nested iseqs
   * share the top iseq's path. */
  long compiled_file = classify_iseq_path(iseq);
  if (compiled_file >= 0) note_repository_compile(iseq);
  if (start_mode == START_LAZY && !lazy_armed) {
    if (compiled_file < 0) return;
    /* Arms the loaded code, this file included. */
    arm_lazily("compile");
  }
  size_t first_record = st.record_count;
  VALUE gc_was_disabled = gc_disable_no_rest();
  arm_tree(iseq, compiled_file);
  if (gc_was_disabled == Qfalse) rb_gc_enable();
  attach_local_trap(iseq, first_record);
  /* The file loads now, so its initialiser lines trap. */
  if (initialiser_root_p(iseq)) {
    long file = classify_iseq_path(iseq);
    if (file >= 0) st.files[file].initialisers_known = true;
  }
  /* After this file is armed: the discovery allocates, and skips what is armed. */
  if (compiled_file >= 0) discover_loaded_code("compile");
}

static void on_event(VALUE data, const rb_trace_arg_t *trace_arg) {
  if (trace_arg->event & trap_event) {
    on_trap(trace_arg);
  } else {
    on_script_compiled(data, trace_arg);
  }
}

#define HOOK_FLAGS (RUBY_EVENT_HOOK_FLAG_SAFE | RUBY_EVENT_HOOK_FLAG_RAW_ARG)

/* A hook in Ruby's hook list, as vm_trace.c defines it from Ruby 2.7 to 4.0. */
typedef struct event_hook {
  rb_event_hook_flag_t hook_flags;
  rb_event_flag_t events;
  rb_event_hook_func_t func;
  VALUE data;
  struct event_hook *next;
  struct {
    rb_thread_t *th;
    unsigned int target_line;
  } filter;
} event_hook_t;

/* Every event Ruby's Coverage fires walks the whole hook list, so with SimpleCov each
 * hook costs a few nanoseconds per executed line. Ruby refuses one hook for an internal
 * event, the trap, and a normal one, script_compiled, though it dispatches both through
 * the same list: the compile event joins the trap hook once Ruby has linked it. Returns
 * false, changing nothing, unless the head of the list is that hook. */
static bool add_compile_event_to_trap_hook(void) {
  /* Where Ruby linked the hook. GET_EC() needs a symbol that libruby does not export. */
  const rb_thread_t *thread = (const rb_thread_t *)RTYPEDDATA_DATA(rb_thread_current());
  if (!thread || !thread->ec) return false;
  rb_hook_list_t *list = rb_ec_ractor_hooks(thread->ec);
  event_hook_t *hook = (event_hook_t *)list->hooks;
  if (!hook || hook->func != (rb_event_hook_func_t)on_event || hook->data != Qnil || hook->events != trap_event ||
      hook->hook_flags != HOOK_FLAGS || hook->filter.th != NULL || hook->filter.target_line != 0) {
    return false;
  }
  hook->events |= RUBY_EVENT_SCRIPT_COMPILED;
  list->events |= RUBY_EVENT_SCRIPT_COMPILED;
  return true;
}

/* ---- discovery of loaded code ---------------------------------------------- */

typedef struct {
  const rb_iseq_t **items;
  size_t count;
  size_t capacity;
  /* Every live iseq the walk saw, and the path object of the last one it left out. */
  size_t live;
  VALUE skipped_pathobj;
} iseq_list_t;

/* Collects the live iseqs that may be repository code. An iseq whose stored realpath lies outside
 * the root is left out while the walk holds it in the cache, and so are the next ones that share
 * its path object, which a file's iseqs do. */
static int collect_iseqs(void *start, void *end, size_t stride, void *data) {
  iseq_list_t *list = (iseq_list_t *)data;
  for (VALUE v = (VALUE)start; v != (VALUE)end; v += stride) {
    if (RBASIC(v)->flags == 0 || BUILTIN_TYPE(v) != T_IMEMO || imemo_type(v) != imemo_iseq) continue;
    list->live++;
    const rb_iseq_t *iseq = (const rb_iseq_t *)v;
    const struct rb_iseq_constant_body *body = ISEQ_BODY(iseq);
    if (!body) continue;
    if (body->location.pathobj == list->skipped_pathobj) continue;
    if (stored_realpath_outside_root_p(rb_iseq_realpath(iseq))) {
      list->skipped_pathobj = body->location.pathobj;
      continue;
    }
    if (!grow((void **)&list->items, &list->capacity, list->count + 1, sizeof(rb_iseq_t *))) return 1;
    list->items[list->count++] = iseq;
  }
  return 0;
}

static double now_seconds(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static void add_to_set(const rb_iseq_t *child, void *set) { st_insert((st_table *)set, (st_data_t)child, 1); }

/* Arms repository code loaded before the start from its outermost live iseqs, so that
 * each nested iseq knows whether it is initialiser code. An iseq whose holder was
 * collected can only run again if it is a method or a block, which are never
 * initialiser code. */
static void arm_loaded_code(void) {
  iseq_list_t list = {.skipped_pathobj = Qundef};
  rb_objspace_each_objects(collect_iseqs, &list);
  st_table *nested = st_init_numtable();
  size_t repository_count = 0;
  last_path_t last = {Qundef, -1};
  for (size_t i = 0; i < list.count; i++) {
    const rb_iseq_t *iseq = list.items[i];
    if (classify_iseq_path_after(iseq, &last) < 0) continue;
    list.items[repository_count++] = iseq;
    const struct rb_iseq_constant_body *body = ISEQ_BODY(iseq);
    if (!body || body->iseq_size == 0 || !ISEQ_EXECUTABLE_P(iseq)) continue;
    bool had_original = ISEQ_ORIGINAL_ISEQ(iseq) != NULL;
    each_child(iseq, rb_iseq_original_iseq(iseq), add_to_set, nested);
    if (!had_original) ISEQ_ORIGINAL_ISEQ_CLEAR(iseq);
  }
  diag_log("loaded-code live_iseqs=%zu candidates=%zu repository_iseqs=%zu", list.live, list.count, repository_count);
  for (size_t i = 0; i < repository_count; i++) {
    if (st_is_member(nested, (st_data_t)list.items[i])) continue;
    size_t first_record = st.record_count;
    arm_tree(list.items[i], classify_iseq_path_after(list.items[i], &last));
    attach_local_trap(list.items[i], first_record);
  }
  st_free_table(nested);
  free(list.items);
}

/* ---- initialisers of files loaded before the start -------------------------- */

/* Instruction numbers from RubyVM::INSTRUCTION_NAMES; -1 when not found. */
static long insn_leave = -1;
static long insn_throw = -1;
static ID id_compile;

/* Whether `iseq`, once it starts, runs each of its instructions in order up to its last
 * one, unless it raises: no jump or branch, no throw, no leave before the last
 * instruction, and no catch table entry but break. A break entry continues right after
 * the call whose block breaks. */
static bool runs_whole_p(const rb_iseq_t *iseq, const VALUE *original) {
  const struct rb_iseq_constant_body *body = ISEQ_BODY(iseq);
  if (body->catch_table) {
    for (unsigned int i = 0; i < body->catch_table->size; i++) {
      if (UNALIGNED_MEMBER_PTR(body->catch_table, entries[i])->type != CATCH_TYPE_BREAK) return false;
    }
  }
  for (unsigned int pos = 0; pos < body->iseq_size;) {
    VALUE insn = original[pos];
    unsigned int length = rb_vm_insn_len_info[insn];
    if ((long)insn == insn_throw || ((long)insn == insn_leave && pos + length < body->iseq_size)) return false;
    const char *types = &rb_vm_insn_op_base[rb_vm_insn_op_offset[insn]];
    for (int j = 0; types[j]; j++) {
      if (types[j] == OPERAND_TYPE_OFFSET || types[j] == OPERAND_TYPE_CDHASH) return false;
    }
    pos += length;
  }
  return true;
}

/* Sets the line of every site that arm_iseq would find in `iseq`. */
static void add_site_lines(const rb_iseq_t *iseq, const VALUE *original, line_bitmap_t *lines) {
  const struct rb_iseq_constant_body *body = ISEQ_BODY(iseq);
  unsigned int entry_count = body->insns_info.size;
  const struct iseq_insn_info_entry *entries = body->insns_info.body;
  if (entry_count == 0 || !entries) return;
  if (body->type == ISEQ_TYPE_TOP || body->type == ISEQ_TYPE_MAIN || body->type == ISEQ_TYPE_EVAL) {
    bool has_events = false;
    for (unsigned int k = 0; k < entry_count && !has_events; k++) has_events = entries[k].events != 0;
    if (!has_events) return;
  }
  for (unsigned int pos = 0; pos < body->iseq_size;) {
    VALUE insn = original[pos];
    unsigned int line = rb_iseq_line_no(iseq, pos);
    if (line > 0) line_bitmap_set(lines, line);
    pos += rb_vm_insn_len_info[insn];
  }
}

/* While walking a fresh compile, an iseq's `initialiser` says whether every iseq holding
 * it ran whole. */
typedef struct {
  pending_iseqs_t *pending;
  bool ran_whole;
} loaded_child_push_t;

static void push_loaded_child(const rb_iseq_t *child, void *data) {
  loaded_child_push_t *push = (loaded_child_push_t *)data;
  if (initialiser_child_p(child, true)) push_pending(push->pending, child, push->ran_whole);
}

static unsigned long count_lines(const line_bitmap_t *lines) {
  unsigned long count = 0;
  for (uint32_t byte = 0; byte < lines->length; byte++) count += (unsigned long)__builtin_popcount(lines->bytes[byte]);
  return count;
}

/* The file's bytes as a UTF-8 string, which is how Ruby reads source; nil if unreadable. */
static VALUE read_source(VALUE path) {
  int fd = open(StringValueCStr(path), O_RDONLY | O_CLOEXEC);
  if (fd < 0) return Qnil;
  struct stat file_stat;
  if (fstat(fd, &file_stat) != 0 || !S_ISREG(file_stat.st_mode) || file_stat.st_size > LONG_MAX) {
    close(fd);
    return Qnil;
  }
  VALUE source = rb_utf8_str_new(NULL, (long)file_stat.st_size);
  char *buffer = RSTRING_PTR(source);
  long length = 0;
  while (length < (long)file_stat.st_size) {
    ssize_t count = read(fd, buffer + length, (size_t)(file_stat.st_size - length));
    if (count < 0 && errno == EINTR) continue;
    if (count <= 0) break;
    length += count;
  }
  close(fd);
  if (length != (long)file_stat.st_size) return Qnil;
  return source;
}

static VALUE compile_source(VALUE data) {
  VALUE *argv = (VALUE *)data;
  return rb_funcallv(rb_cISeq, id_compile, 5, argv);
}

/* Compiles the source of a file that finished loading, without running it. Compiling the
 * source keeps Ruby's Coverage data of the file, which compile_file resets before Ruby
 * 3.4, and $VERBOSE nil keeps its warnings from showing twice. The copy's absolute path
 * is empty, so that code which looks for the file's iseqs in the heap until the GC frees
 * the copy, such as the static dependency scan, skips it. Returns nil if it cannot be
 * compiled. Exceptions other than StandardError and ScriptError, such as an interrupt,
 * propagate. */
static VALUE compile_loaded_file(VALUE path) {
  VALUE source = read_source(path);
  if (NIL_P(source)) return Qnil;
  VALUE argv[5] = {source, path, rb_str_new(NULL, 0), INT2FIX(1), st.compile_options};
  VALUE errinfo = rb_errinfo();
  VALUE verbose = ruby_verbose;
  ruby_verbose = Qnil;
  int state = 0;
  VALUE compiled = rb_protect(compile_source, (VALUE)argv, &state);
  ruby_verbose = verbose;
  if (state) {
    VALUE error = rb_errinfo();
    if (state != TAG_RAISE ||
        (!rb_obj_is_kind_of(error, rb_eStandardError) && !rb_obj_is_kind_of(error, rb_eScriptError))) {
      st.crediting_loaded_files = false;
      rb_jump_tag(state);
    }
    rb_set_errinfo(errinfo);
    return Qnil;
  }
  return rb_obj_is_kind_of(compiled, rb_cISeq) ? compiled : Qnil;
}

/* A required file is in $LOADED_FEATURES once its top-level iseq has run to its end. An
 * initialiser iseq without branches then ran whole if every iseq holding it did, since
 * initialiser code runs once per load. Lines of the other initialiser iseqs may not have
 * run and are left out. */
static void credit_loaded_file(long file, VALUE path) {
  VALUE compiled = compile_loaded_file(path);
  if (NIL_P(compiled)) {
    st.stats.loaded_file_failures++;
    return;
  }

  line_bitmap_t credited = {0};
  line_bitmap_t left = {0};
  pending_iseqs_t pending = {0};
  /* Raw iseq pointers stay valid only while no GC can move or free them. */
  VALUE gc_was_disabled = rb_gc_disable();
  push_pending(&pending, rb_iseqw_to_iseq(compiled), true);
  while (pending.count > 0) {
    pending_iseq_t next = pending.items[--pending.count];
    const struct rb_iseq_constant_body *body = ISEQ_BODY(next.iseq);
    if (!body || body->iseq_size == 0 || !ISEQ_EXECUTABLE_P(next.iseq)) continue;
    bool had_original = ISEQ_ORIGINAL_ISEQ(next.iseq) != NULL;
    const VALUE *original = rb_iseq_original_iseq(next.iseq);
    bool ran_whole = next.initialiser && runs_whole_p(next.iseq, original);
    add_site_lines(next.iseq, original, ran_whole ? &credited : &left);
    loaded_child_push_t push = {&pending, ran_whole};
    each_child(next.iseq, original, push_loaded_child, &push);
    if (!had_original) ISEQ_ORIGINAL_ISEQ_CLEAR(next.iseq);
  }
  free(pending.items);
  if (gc_was_disabled == Qfalse) rb_gc_enable();
  RB_GC_GUARD(compiled);

  /* A line that a credited iseq shares with another, such as a class line, ran. */
  for (uint32_t byte = 0; byte < left.length && byte < credited.length; byte++) left.bytes[byte] &= ~credited.bytes[byte];
  unsigned long left_count = count_lines(&left);
  st.stats.loaded_lines_credited += count_lines(&credited);
  st.stats.loaded_lines_left += left_count;
  if (left_count) st.stats.loaded_files_with_branches++;
  line_bitmap_or(&st.files[file].init_lines, &credited);
  line_bitmap_or(&st.files[file].initialisers_left, &left);
  free(credited.bytes);
  free(left.bytes);
}

/* Credits the initialisers of the repository files that loaded while the collector did
 * not run. */
static void credit_loaded_files(void) {
  if (insn_leave < 0 || insn_throw < 0) return;
  VALUE features = rb_gv_get("$LOADED_FEATURES");
  if (!RB_TYPE_P(features, T_ARRAY)) return;
  double started_at = now_seconds();
  features = rb_ary_dup(features);
  st.crediting_loaded_files = true;
  for (long i = 0; i < RARRAY_LEN(features); i++) {
    VALUE path = RARRAY_AREF(features, i);
    if (!RB_TYPE_P(path, T_STRING)) continue;
    /* The discovery classified the files whose code is still live. Most of the others
     * are libraries, and the path they loaded from shows it, which saves resolving each
     * one; a repository file among them that loaded through a symlink from outside the
     * root is skipped too. */
    long file;
    VALUE cached = rb_hash_lookup2(st.path_cache, path, Qundef);
    if (cached != Qundef) {
      file = cached == Qfalse ? -1 : FIX2LONG(cached);
    } else {
      if (!repository_path_p(RSTRING_PTR(path), (size_t)RSTRING_LEN(path))) continue;
      file = classify_path(path);
    }
    if (file < 0 || st.files[file].initialisers_known) continue;
    st.files[file].initialisers_known = true;
    st.stats.loaded_files++;
    credit_loaded_file(file, path);
  }
  st.crediting_loaded_files = false;
  st.stats.loaded_files_seconds += now_seconds() - started_at;
  RB_GC_GUARD(features);
}

/* ---- Ractors ---------------------------------------------------------------- */

/* Before Ruby 4, the GC that frees a Ractor sets the VM's global event flags to that
 * Ractor's hooks: none. The VM checks those flags before it dispatches an instruction
 * event, so no trap fires until a hook of the main Ractor is added or removed, which sets
 * the flags from the main Ractor's hooks again. The cleared flags also turn off the GC's
 * own events, so the end of the GC step that freed the Ractor cannot be hooked. Once a
 * Ractor other than the main one has run, the start of every GC step that the main Ractor
 * runs asks for a postponed job, which sets the flags again when the thread next checks
 * for interrupts: when a method returns or a loop goes round. For the GC steps of other
 * Ractors, the first context boundary after GC activity also sets them. */

#if RUBY_API_VERSION_MAJOR < 4
static VALUE gc_state_key;
static VALUE gc_state_none;

static void on_event_flag_sync(VALUE data, const rb_trace_arg_t *trace_arg) {}

/* Adding or removing any hook sets the flags from the main Ractor's hooks. With local traps
 * only the compile hook needs them, and a hook for the trap event would make the VM trace
 * every iseq. */
static void set_event_flags(void) {
  rb_event_flag_t events = local_traps_p() || (start_mode == START_LAZY && !lazy_armed) ? RUBY_EVENT_SCRIPT_COMPILED : trap_event;
  rb_add_event_hook2((rb_event_hook_func_t)on_event_flag_sync, events, Qnil, HOOK_FLAGS);
  rb_remove_event_hook((rb_event_hook_func_t)on_event_flag_sync);
}

static bool on_main_ractor(void) {
  const rb_thread_t *thread = (const rb_thread_t *)RTYPEDDATA_DATA(rb_thread_current());
  return thread && thread->ractor == thread->vm->ractor.main_ractor;
}

/* Any thread that checks for interrupts may run the job. */
static void restore_event_flags(void *unused) {
  if (!st.started || !on_main_ractor()) return;
  set_event_flags();
  st.stats.gc_event_flag_syncs++;
}

#if RUBY_API_VERSION_MAJOR == 3 && RUBY_API_VERSION_MINOR < 3
static void request_event_flag_restore(void) { rb_postponed_job_register_one(0, restore_event_flags, NULL); }
#else
static rb_postponed_job_handle_t restore_event_flags_job = POSTPONED_JOB_HANDLE_INVALID;

static void request_event_flag_restore(void) {
  if (restore_event_flags_job != POSTPONED_JOB_HANDLE_INVALID) rb_postponed_job_trigger(restore_event_flags_job);
}
#endif

static void on_gc_enter(VALUE data, const rb_trace_arg_t *trace_arg) {
  if (!st.ractor_seen) {
    if (st.vm->ractor.cnt < 2) return;
    st.ractor_seen = true;
  }
  request_event_flag_restore();
}

/* Ruby counts a Ractor before it starts the Ractor's thread, so this sees a Ractor that
 * finishes between two GC steps. */
static void on_thread_start(rb_event_flag_t event, const rb_internal_thread_event_data_t *event_data, void *unused) {
  if (st.vm->ractor.cnt > 1) st.ractor_seen = true;
}

static void watch_ractors(void) {
  st.vm = ((const rb_thread_t *)RTYPEDDATA_DATA(rb_thread_current()))->vm;
  if (st.vm->ractor.cnt > 1) st.ractor_seen = true;
  if (!st.thread_start_hook) {
    st.thread_start_hook = rb_internal_thread_add_event_hook(on_thread_start, RUBY_INTERNAL_THREAD_EVENT_STARTED, NULL);
  }
#if !(RUBY_API_VERSION_MAJOR == 3 && RUBY_API_VERSION_MINOR < 3)
  if (restore_event_flags_job == POSTPONED_JOB_HANDLE_INVALID) {
    restore_event_flags_job = rb_postponed_job_preregister(0, restore_event_flags, NULL);
  }
#endif
  rb_add_event_hook2((rb_event_hook_func_t)on_gc_enter, RUBY_INTERNAL_EVENT_GC_ENTER, Qnil, HOOK_FLAGS);
}

static void unwatch_ractors(void) {
  rb_remove_event_hook((rb_event_hook_func_t)on_gc_enter);
  if (st.thread_start_hook) {
    rb_internal_thread_remove_event_hook(st.thread_start_hook);
    st.thread_start_hook = NULL;
  }
}

/* With no other Ractor running, the flags keep their value. */
static void sync_event_flags(void) {
  if (rb_gc_count() == st.gc_count_at_flag_sync && !st.gc_running_at_flag_sync) return;
  set_event_flags();
  st.stats.event_flag_syncs++;
  /* A lazy sweep still running can free a Ractor before the next GC starts. */
  st.gc_count_at_flag_sync = rb_gc_count();
  st.gc_running_at_flag_sync = rb_gc_latest_gc_info(gc_state_key) != gc_state_none;
}
#else
/* Ruby 4 checks the hooks of the running Ractor instead. */
static void watch_ractors(void) {}
static void unwatch_ractors(void) {}
static void sync_event_flags(void) {}
#endif

/* ---- the public-line fallback (diagnostic) --------------------------------- */

static const rb_execution_context_t *current_ec(void) {
  const rb_thread_t *thread = (const rb_thread_t *)RTYPEDDATA_DATA(rb_thread_current());
  return thread ? thread->ec : NULL;
}

/* A global hook that sees, or is about to see, line events: a user's TracePoint(:line),
 * set_trace_func, a debugger stepping, or the debug gem's session, which keeps thread_begin and
 * thread_end TracePoints on from its require and places breakpoints from the line events that
 * RubyVM::InstructionSequence#to_a shows. Public-line mode adds none of these. */
static bool observer_hook_p(const rb_execution_context_t *ec) {
  return ec && (rb_ec_ractor_hooks(ec)->events & (RUBY_EVENT_LINE | RUBY_EVENT_THREAD_BEGIN | RUBY_EVENT_THREAD_END));
}

/* A targeted hook on `iseq` other than the collector's TracePoint `own`, such as a debug gem
 * breakpoint: line breakpoints see stamped line events, and call breakpoints mean a debugger
 * is about to step. Ruby 4 keeps targeted hooks per Ractor, behind functions libruby does not
 * export. */
static bool foreign_local_hook_p(const rb_iseq_t *iseq, VALUE own) {
#if RUBY_API_VERSION_MAJOR >= 4
  return false;
#else
  const rb_hook_list_t *list = iseq->aux.exec.local_hooks;
  if (!list) return false;
  for (const event_hook_t *hook = (const event_hook_t *)list->hooks; hook; hook = hook->next) {
    if (hook->data != own && !(hook->hook_flags & RUBY_EVENT_HOOK_FLAG_DELETED)) return true;
  }
  return false;
#endif
}

/* Moves a public-line process to the global trap hook for good: clears the line stamps,
 * disables the per-file TracePoints, and arms every known site again with the trap event.
 * Sites keep their numbers, so what open contexts recorded stays valid. */
static void switch_to_global_trap(const char *reason) {
  if (!public_line_fallback || !public_line_p() || !st.started) return;
  double started_at = now_seconds();
  fallback_reason = reason;
  for (size_t i = 0; i < st.site_count; i++) {
    site_t *site = &st.sites[i];
    if (site->flags & SITE_ENTRY_FLAGGED) site->entry->events &= ~RUBY_EVENT_LINE;
    site->flags &= ~(SITE_ENTRY_FLAGGED | SITE_ARMED | SITE_DIRTY | SITE_SHARED);
  }
  st.dirty.count = 0;
  /* Ruby recomputes each iseq's trace instructions without the stamps. */
  for (long i = 0; i < RARRAY_LEN(local_trap_points); i++) {
    rb_tracepoint_disable(RARRAY_AREF(RARRAY_AREF(local_trap_points, i), 1));
  }
  rb_ary_clear(local_trap_points);

  start_mode = START_FULL;
  trap_event = TRAP_EVENT;
  /* Before any stamp: adding the hook makes the VM trace what carries the event, heap-wide. */
  rb_add_event_hook2((rb_event_hook_func_t)on_event, trap_event, Qnil, HOOK_FLAGS);
  st.trap_hook_installed = true;
  VALUE gc_was_disabled = rb_gc_disable();
  for (size_t r = 0; r < st.record_count; r++) {
    iseq_record_t *record = &st.records[r];
    if (branch_coverage_p(record->iseq) && !add_spare_branch_counter(record->iseq)) {
      st.stats.iseqs_skipped++;
      continue;
    }
    site_t *sites = &st.sites[record->first_site];
    for (uint32_t i = 0; i < record->site_count; i++) {
      if (sites[i].entry->events & trap_event) sites[i].flags |= SITE_SHARED;
    }
    for (uint32_t i = 0; i < record->site_count; i++) {
      if ((sites[i].flags & SITE_INIT) && (sites[i].flags & SITE_INIT_SEEN)) continue;
      arm(&sites[i]);
    }
    if (st.yjit_guarded) guard_iseq(record);
  }
  if (gc_was_disabled == Qfalse) rb_gc_enable();
  if (st.yjit_guarded) invalidate_yjit_code();
  fallback_seconds = now_seconds() - started_at;
  diag_log("fallback %s seconds=%.6f records=%zu sites=%zu", reason, fallback_seconds, st.record_count, st.site_count);
}

/* Runs after each trap of a per-file TracePoint, so a hook that saw a stamped line event sees at
 * most that one. */
static void check_line_observers(const rb_trace_arg_t *trace_arg, VALUE own) {
  if (observer_hook_p(trace_arg->ec)) {
    switch_to_global_trap("global line or thread hook at a trap");
  } else if (trace_arg->cfp && trace_arg->cfp->iseq && foreign_local_hook_p(trace_arg->cfp->iseq, own)) {
    switch_to_global_trap("targeted hook at a trap");
  }
}

/* ---- the discovery of code loaded before a start ---------------------------- */

/* Whether a repository file is in $LOADED_FEATURES; with `uncredited`, one whose initialisers
 * the collector has neither credited nor seen run. */
static bool repository_feature_loaded(bool uncredited) {
  VALUE features = rb_gv_get("$LOADED_FEATURES");
  for (long i = 0; RB_TYPE_P(features, T_ARRAY) && i < RARRAY_LEN(features); i++) {
    VALUE path = RARRAY_AREF(features, i);
    if (!RB_TYPE_P(path, T_STRING) || !repository_path_p(RSTRING_PTR(path), (size_t)RSTRING_LEN(path))) continue;
    long file = classify_path(path);
    if (file >= 0 && (!uncredited || !st.files[file].initialisers_known)) return true;
  }
  RB_GC_GUARD(features);
  return false;
}

/* Whether the current thread runs repository code, such as a test helper that starts the
 * collector while it loads. */
static bool repository_frame_on_stack(void) {
  const rb_execution_context_t *ec = current_ec();
  if (!ec) return false;
  const rb_control_frame_t *end = RUBY_VM_END_CONTROL_FRAME(ec);
  for (const rb_control_frame_t *cfp = ec->cfp; cfp < end; cfp = RUBY_VM_PREVIOUS_CONTROL_FRAME(cfp)) {
    if (VM_FRAME_RUBYFRAME_P(cfp) && cfp->iseq && classify_iseq_path(cfp->iseq) >= 0) return true;
  }
  return false;
}

/* Arms the repository code live now, then credits the initialisers of the repository files
 * that loaded while the collector did not run. */
static void discover_loaded_code(const char *trigger) {
  if (!discovery_pending) return;
  discovery_pending = false;
  discovery_state = trigger;
  double started_at = now_seconds();
  VALUE gc_was_disabled = rb_gc_disable();
  arm_loaded_code();
  if (gc_was_disabled == Qfalse) rb_gc_enable();
  double armed_at = now_seconds();
  st.stats.discovery_seconds += armed_at - started_at;
  /* After the discovery, which would arm the iseqs it compiles. */
  credit_loaded_files();
  diag_log("discovery %s arm_seconds=%.6f credit_seconds=%.6f", trigger, armed_at - started_at,
           now_seconds() - armed_at);
}

/* Finding the code live at a start walks the whole heap. The discovery runs at the start when
 * the start runs inside repository code, whose next lines must trap. It waits for the first
 * repository compile, context, record or read of the shared lines when a repository file loaded
 * before the start, since that file's code can run again. Otherwise no repository code is
 * known to be live, as in the image of `bundle exec`, and it never runs. Code that a string
 * evaluated with a repository path before the start, or a file that loaded then through a
 * symlink from outside the root, is then not armed. */
static void plan_discovery(void) {
  double started_at = now_seconds();
  discovery_pending = true;
  if (eager_discovery || repository_frame_on_stack()) {
    discover_loaded_code("start");
    return;
  }
  if (repository_feature_loaded(true)) {
    discovery_state = "pending";
  } else {
    discovery_pending = false;
    discovery_state = "none";
  }
  diag_log("discovery %s check_seconds=%.6f", discovery_state, now_seconds() - started_at);
}

/* ---- the lazy start (diagnostic) -------------------------------------------- */

static void rearm_known_sites(void);

/* What a full start does after installing its hooks. */
static void arm_lazily(const char *trigger) {
  if (lazy_armed) return;
  lazy_armed = true;
  rb_add_event_hook2((rb_event_hook_func_t)on_event, trap_event, Qnil, HOOK_FLAGS);
  st.trap_hook_installed = true;
  watch_ractors();
  VALUE gc_was_disabled = rb_gc_disable();
  rearm_known_sites();
  arm_loaded_code();
  if (gc_was_disabled == Qfalse) rb_gc_enable();
  credit_loaded_files();
  diag_log("lazy-armed %s", trigger);
}

/* ---- contexts --------------------------------------------------------------- */

static void rearm_dirty_sites(void) {
  bool repaired = false;
  for (size_t i = 0; i < st.dirty.count; i++) {
    site_t *site = &st.sites[st.dirty.items[i]];
    site->flags &= ~SITE_DIRTY;
    /* Before arming, which would restore a guard site and hide the damage. */
    if (st.yjit_guarded && repair_guards(&st.records[site->record])) repaired = true;
    arm(site);
  }
  if (repaired) invalidate_yjit_code();
  st.stats.rearms += st.dirty.count;
  st.dirty.count = 0;
}

static void context_clear(context_t *context) {
  for (size_t i = 0; i < context->hit_count; i++) bit_clear(context->bits, context->hits[i].site);
  context->hit_count = 0;
}

static void remove_open(size_t index) {
  for (size_t i = 0; i < st.open_count; i++) {
    if (st.open_contexts[i] == index) {
      st.open_contexts[i] = st.open_contexts[--st.open_count];
      return;
    }
  }
}

static VALUE line_collector_open_context(int argc, VALUE *argv, VALUE self) {
  VALUE fixture;
  rb_scan_args(argc, argv, "01", &fixture);
  if (!st.started) return Qnil;
  discover_loaded_code("context");
  if (public_line_fallback && public_line_p() && observer_hook_p(current_ec())) {
    switch_to_global_trap("global line or thread hook at a context open");
  }

  size_t index = st.context_count;
  for (size_t i = 0; i < st.context_count; i++) {
    if (st.contexts[i].serial == 0) {
      index = i;
      break;
    }
  }
  if (index == st.context_count) {
    size_t capacity = st.context_capacity;
    if (!grow((void **)&st.contexts, &capacity, st.context_count + 1, sizeof(context_t))) return Qnil;
    st.context_capacity = capacity;
    memset(&st.contexts[index], 0, sizeof(context_t));
    st.context_count++;
  }
  context_t *context = &st.contexts[index];
  if (!context->bits) {
    context->bits = calloc(st.bit_words ? st.bit_words : 1, sizeof(uint64_t));
    if (!context->bits) {
      st.stats.allocation_failures++;
      return Qnil;
    }
  }
  size_t open_capacity = st.open_capacity;
  if (!grow((void **)&st.open_contexts, &open_capacity, st.open_count + 1, sizeof(uint32_t))) return Qnil;
  st.open_capacity = open_capacity;

  context->serial = ++st.next_serial;
  context->open = true;
  context->fixture = RTEST(fixture);
  context->hit_count = 0;
  st.open_contexts[st.open_count++] = (uint32_t)index;
  /* YJIT can be turned on at runtime (RubyVM::YJIT.enable). */
  if (!st.yjit_guarded && yjit_enabled()) enable_yjit_guards();
  sync_event_flags();
  rearm_dirty_sites();
  return LONG2FIX(context->serial);
}

static void close_open_context(context_t *context) {
  context->open = false;
  remove_open((size_t)(context - st.contexts));
  sync_event_flags();
  /* What runs until the next context opens is unowned, and only armed sites record it. */
  if (st.open_count == 0) rearm_dirty_sites();
}

static VALUE line_collector_close_context(VALUE self, VALUE serial) {
  context_t *context = FIXNUM_P(serial) ? context_by_serial(FIX2LONG(serial)) : NULL;
  if (!context || !context->open) return Qfalse;
  close_open_context(context);
  return Qtrue;
}

/* Frees the slot of a closed context. A fixture's lines stay in the suite setup lines. */
static void release_closed_context(context_t *context) {
  if (context->fixture) {
    for (size_t i = 0; i < context->hit_count; i++) {
      const hit_t *hit = &context->hits[i];
      line_bitmap_set(&st.files[hit->file].suite_setup_lines, hit->line);
    }
  }
  context_clear(context);
  context->serial = 0;
}

static void release_context(context_t *context) {
  if (context->open) close_open_context(context);
  release_closed_context(context);
}

static void add_context_lines(context_t *context, uint32_t epoch) {
  for (size_t i = 0; i < context->hit_count; i++) {
    const hit_t *hit = &context->hits[i];
    file_t *file = &st.files[hit->file];
    if (file->scratch_epoch != epoch) {
      file->scratch_epoch = epoch;
      if (file->scratch.length) memset(file->scratch.bytes, 0, file->scratch.length);
      id_vector_push(&st.touched, hit->file);
    }
    line_bitmap_set(&file->scratch, hit->line);
  }
}

/* ---- msgpack ---------------------------------------------------------------- */

/* Coverage is packed here as msgpack-ruby packs it from Ruby: a path is a UTF-8 String,
 * which it writes as str, and a bitmap a binary String, which it writes as bin. */

static const uint8_t FILENAME_KEY[] = {0xa8, 'f', 'i', 'l', 'e', 'n', 'a', 'm', 'e'};
static const uint8_t BITMAP_KEY[] = {0xa6, 'b', 'i', 't', 'm', 'a', 'p'};
#define MAP_OF_TWO 0x82

static size_t str_header_size(size_t length) { return length < 32 ? 1 : length < 256 ? 2 : length < 65536 ? 3 : 5; }

static size_t bin_header_size(size_t length) { return length < 256 ? 2 : length < 65536 ? 3 : 5; }

static uint8_t *pack_length(uint8_t *out, uint8_t marker, uint64_t length, int width) {
  *out++ = marker;
  for (int shift = (width - 1) * 8; shift >= 0; shift -= 8) *out++ = (uint8_t)(length >> shift);
  return out;
}

static uint8_t *pack_str_header(uint8_t *out, size_t length) {
  if (length < 32) {
    *out++ = (uint8_t)(0xa0 | length);
    return out;
  }
  if (length < 256) return pack_length(out, 0xd9, length, 1);
  if (length < 65536) return pack_length(out, 0xda, length, 2);
  return pack_length(out, 0xdb, length, 4);
}

static uint8_t *pack_bin_header(uint8_t *out, size_t length) {
  if (length < 256) return pack_length(out, 0xc4, length, 1);
  if (length < 65536) return pack_length(out, 0xc5, length, 2);
  return pack_length(out, 0xc6, length, 4);
}

static uint8_t *pack_bytes(uint8_t *out, const void *bytes, size_t length) {
  memcpy(out, bytes, length);
  return out + length;
}

static size_t packed_file_size(const file_t *file) {
  size_t path_length = (size_t)RSTRING_LEN(file->path);
  size_t bitmap_length = line_bitmap_used_length(&file->scratch);
  return 1 + sizeof(FILENAME_KEY) + str_header_size(path_length) + path_length + sizeof(BITMAP_KEY) +
         bin_header_size(bitmap_length) + bitmap_length;
}

/* {"filename" => path, "bitmap" => the scratch bitmap} */
static uint8_t *pack_file(uint8_t *out, const file_t *file) {
  size_t path_length = (size_t)RSTRING_LEN(file->path);
  size_t bitmap_length = line_bitmap_used_length(&file->scratch);
  *out++ = MAP_OF_TWO;
  out = pack_bytes(out, FILENAME_KEY, sizeof(FILENAME_KEY));
  out = pack_str_header(out, path_length);
  out = pack_bytes(out, RSTRING_PTR(file->path), path_length);
  out = pack_bytes(out, BITMAP_KEY, sizeof(BITMAP_KEY));
  out = pack_bin_header(out, bitmap_length);
  return pack_bytes(out, file->scratch.bytes, bitmap_length);
}

static VALUE coverage_result(size_t count, VALUE packed, VALUE paths) {
  VALUE result = rb_ary_new_capa(3);
  rb_ary_push(result, SIZET2NUM(count));
  rb_ary_push(result, packed);
  rb_ary_push(result, paths);
  return result;
}

/* Puts Cov(T) = Own(T) ∪ Fixture(T) ∪ the initialiser lines of every file with a line in
 * either in the scratch bitmaps of the files in st.touched, and releases the context. Returns
 * the epoch that marks those files. A NULL context records no file. */
static uint32_t collect_record(context_t *context, VALUE fixture_serials) {
  uint32_t epoch = ++st.epoch;
  st.touched.count = 0;
  if (!context) return epoch;

  add_context_lines(context, epoch);
  if (RB_TYPE_P(fixture_serials, T_ARRAY)) {
    for (long i = 0; i < RARRAY_LEN(fixture_serials); i++) {
      VALUE fixture_serial = RARRAY_AREF(fixture_serials, i);
      context_t *fixture = FIXNUM_P(fixture_serial) ? context_by_serial(FIX2LONG(fixture_serial)) : NULL;
      if (fixture && fixture != context) add_context_lines(fixture, epoch);
    }
  }
  /* Released first: an allocation after this that fails raises, and must not leak the
   * context. Releasing reads no scratch bitmap. */
  release_context(context);
  for (size_t i = 0; i < st.touched.count; i++) {
    file_t *file = &st.files[st.touched.items[i]];
    line_bitmap_or(&file->scratch, &file->init_lines);
  }
  return epoch;
}

/* Cov(T), as [file count, one msgpack map {"filename", "bitmap"} per file, back to back,
 * the files' paths]. Packing it here makes one object per test, where a Hash of Strings
 * made one per file and the writer then packed them one by one. The paths are the
 * collector's own frozen Strings, so the caller can look a file up without unpacking.
 * Releases the test's context. */
static VALUE line_collector_coverage(VALUE self, VALUE serial, VALUE fixture_serials) {
  context_t *context = FIXNUM_P(serial) ? context_by_serial(FIX2LONG(serial)) : NULL;
  if (!context) return coverage_result(0, rb_str_new(NULL, 0), rb_ary_new());

  collect_record(context, fixture_serials);
  size_t size = 0;
  for (size_t i = 0; i < st.touched.count; i++) size += packed_file_size(&st.files[st.touched.items[i]]);
  VALUE packed = rb_str_new(NULL, (long)size);
  VALUE paths = rb_ary_new_capa((long)st.touched.count);
  uint8_t *out = (uint8_t *)RSTRING_PTR(packed);
  for (size_t i = 0; i < st.touched.count; i++) {
    const file_t *file = &st.files[st.touched.items[i]];
    out = pack_file(out, file);
    rb_ary_push(paths, file->path);
  }
  return coverage_result(st.touched.count, packed, paths);
}

/* ---- a test's coverage event ------------------------------------------------- */

/* The event is packed as Coverage::Event#to_msgpack packs one from Ruby, keys in its order. */
static const uint8_t TEST_SESSION_ID_KEY[] = {0xaf, 't', 'e', 's', 't', '_', 's', 'e', 's', 's', 'i', 'o', 'n', '_', 'i', 'd'};
static const uint8_t TEST_SUITE_ID_KEY[] = {0xad, 't', 'e', 's', 't', '_', 's', 'u', 'i', 't', 'e', '_', 'i', 'd'};
static const uint8_t SPAN_ID_KEY[] = {0xa7, 's', 'p', 'a', 'n', '_', 'i', 'd'};
static const uint8_t FILES_KEY[] = {0xa5, 'f', 'i', 'l', 'e', 's'};
#define MAP_OF_ONE 0x81
#define MAP_OF_FOUR 0x84
#define PACKED_INTEGER_SIZE_MAX 9
#define ARRAY_HEADER_SIZE_MAX 5
/* Past this many files without lines, a Hash finds the repeated ones; below it, comparing
 * each with the ones kept before it is faster. */
#define FEW_FILES 32

enum { FILE_DROPPED, FILE_KEPT, FILE_KEPT_TRANSCODED };

/* An id as the event packs it: id.to_s.to_i. */
static VALUE id_integer(VALUE id) {
  if (RB_INTEGER_TYPE_P(id)) return id;
  if (NIL_P(id)) return INT2FIX(0);
  return rb_str_to_inum(rb_obj_as_string(id), 10, FALSE);
}

/* An Integer as msgpack-ruby packs it: in the fewest bytes, unsigned unless it is negative.
 * Raises RangeError when it does not fit in 64 bits, as msgpack-ruby does. */
static uint8_t *pack_integer(uint8_t *out, VALUE integer) {
  bool negative = FIXNUM_P(integer) ? FIX2LONG(integer) < 0 : !rb_big_sign(integer);
  if (!negative) {
    uint64_t value = FIXNUM_P(integer) ? (uint64_t)FIX2LONG(integer) : (uint64_t)rb_big2ull(integer);
    if (value < 128) {
      *out++ = (uint8_t)value;
      return out;
    }
    if (value < 256) return pack_length(out, 0xcc, value, 1);
    if (value < 65536) return pack_length(out, 0xcd, value, 2);
    if (value < 4294967296ULL) return pack_length(out, 0xce, value, 4);
    return pack_length(out, 0xcf, value, 8);
  }
  int64_t value = FIXNUM_P(integer) ? (int64_t)FIX2LONG(integer) : (int64_t)rb_big2ll(integer);
  if (value >= -32) {
    *out++ = (uint8_t)value;
    return out;
  }
  if (value >= -128) return pack_length(out, 0xd0, (uint64_t)value, 1);
  if (value >= -32768) return pack_length(out, 0xd1, (uint64_t)value, 2);
  if (value >= -2147483648LL) return pack_length(out, 0xd2, (uint64_t)value, 4);
  return pack_length(out, 0xd3, (uint64_t)value, 8);
}

static uint8_t *pack_array_header(uint8_t *out, size_t count) {
  if (count < 16) {
    *out++ = (uint8_t)(0x90 | count);
    return out;
  }
  if (count < 65536) return pack_length(out, 0xdc, count, 2);
  return pack_length(out, 0xdd, count, 4);
}

static bool binary_string_p(VALUE string) { return rb_enc_get_index(string) == rb_ascii8bit_encindex(); }

/* Whether msgpack-ruby packs the String's bytes as they are: as bin when it is binary, as
 * str when it is UTF-8 or US-ASCII, or in an ASCII-compatible encoding with only 7-bit
 * characters. It transcodes any other String to UTF-8 first. */
static bool packed_as_is_p(VALUE string) {
  int index = rb_enc_get_index(string);
  if (index == rb_ascii8bit_encindex() || index == rb_utf8_encindex() || index == rb_usascii_encindex()) return true;
  return rb_enc_asciicompat(rb_enc_from_index(index)) && rb_enc_str_coderange(string) == ENC_CODERANGE_7BIT;
}

/* {"filename" => path}, with path as bin when it is binary and as str otherwise. */
static size_t packed_file_without_lines_size(VALUE path) {
  size_t length = (size_t)RSTRING_LEN(path);
  return 1 + sizeof(FILENAME_KEY) + (binary_string_p(path) ? bin_header_size(length) : str_header_size(length)) +
         length;
}

static uint8_t *pack_file_without_lines(uint8_t *out, VALUE path) {
  size_t length = (size_t)RSTRING_LEN(path);
  *out++ = MAP_OF_ONE;
  out = pack_bytes(out, FILENAME_KEY, sizeof(FILENAME_KEY));
  out = binary_string_p(path) ? pack_bin_header(out, length) : pack_str_header(out, length);
  return pack_bytes(out, RSTRING_PTR(path), length);
}

/* Whether the record being built has lines in the file at the repository-relative path. */
static bool has_lines_p(VALUE path, uint32_t epoch) {
  if (st.touched.count == 0 || !RB_TYPE_P(st.files_by_path, T_HASH)) return false;
  VALUE file = rb_hash_lookup2(st.files_by_path, path, Qnil);
  if (!FIXNUM_P(file) || FIX2LONG(file) < 0 || (size_t)FIX2LONG(file) >= st.file_count) return false;
  return st.files[FIX2LONG(file)].scratch_epoch == epoch;
}

/* Cov(T) as the test's coverage event: {"test_session_id", "test_suite_id", "span_id",
 * "files"}, with each id packed as id.to_s.to_i. The files are a map {"filename", "bitmap"}
 * per file with lines, then a map {"filename"} for each file without lines that is not empty,
 * has no lines in the record and is not named before it. Those are files_without_lines, then
 * the source file unless it is nil, all repository-relative Strings.
 *
 * Returns [file count, the packed event], or nil when no file has lines and
 * files_without_lines is empty: the source file alone makes no event. Releases the test's
 * context; a serial without one records no file. */
static VALUE line_collector_coverage_event(VALUE self, VALUE serial, VALUE fixture_serials, VALUE test_session_id,
                                           VALUE test_suite_id, VALUE span_id, VALUE files_without_lines,
                                           VALUE source_file) {
  context_t *context = FIXNUM_P(serial) ? context_by_serial(FIX2LONG(serial)) : NULL;
  uint32_t epoch = collect_record(context, fixture_serials);

  /* Everything that can raise or allocate comes after the context is released, and before
   * the event's String is: a collection that compacts may move an embedded String. */
  Check_Type(files_without_lines, T_ARRAY);
  long listed = RARRAY_LEN(files_without_lines);
  if (st.touched.count == 0 && listed == 0) return Qnil;
  /* Packed before the event's String exists, so an id that does not fit raises first. */
  uint8_t packed_ids[3 * PACKED_INTEGER_SIZE_MAX];
  uint8_t *ids_end = pack_integer(packed_ids, id_integer(test_session_id));
  size_t suite_id_offset = (size_t)(ids_end - packed_ids);
  ids_end = pack_integer(ids_end, id_integer(test_suite_id));
  size_t span_id_offset = (size_t)(ids_end - packed_ids);
  ids_end = pack_integer(ids_end, id_integer(span_id));
  size_t ids_size = (size_t)(ids_end - packed_ids);
  for (long i = 0; i < listed; i++) Check_Type(RARRAY_AREF(files_without_lines, i), T_STRING);
  if (!NIL_P(source_file)) Check_Type(source_file, T_STRING);

  long count = listed + (NIL_P(source_file) ? 0 : 1);
  VALUE state_buffer;
  uint8_t *state = ALLOCV_N(uint8_t, state_buffer, count > 0 ? count : 1);
  VALUE seen = count > FEW_FILES ? rb_hash_new() : Qnil;
  VALUE transcoded = Qnil;
  size_t kept = 0;
  size_t size = 1 + sizeof(TEST_SESSION_ID_KEY) + sizeof(TEST_SUITE_ID_KEY) + sizeof(SPAN_ID_KEY) + ids_size +
                sizeof(FILES_KEY) + ARRAY_HEADER_SIZE_MAX;
  for (size_t i = 0; i < st.touched.count; i++) size += packed_file_size(&st.files[st.touched.items[i]]);
  for (long i = 0; i < count; i++) {
    VALUE path = i < listed ? RARRAY_AREF(files_without_lines, i) : source_file;
    state[i] = FILE_DROPPED;
    if (RSTRING_LEN(path) == 0 || has_lines_p(path, epoch)) continue;
    if (NIL_P(seen)) {
      bool repeated = false;
      for (long j = 0; j < i && !repeated; j++) {
        if (state[j] == FILE_DROPPED) continue;
        repeated = rb_str_equal(j < listed ? RARRAY_AREF(files_without_lines, j) : source_file, path) == Qtrue;
      }
      if (repeated) continue;
    } else {
      if (rb_hash_lookup2(seen, path, Qfalse) != Qfalse) continue;
      rb_hash_aset(seen, path, Qtrue);
    }
    if (packed_as_is_p(path)) {
      state[i] = FILE_KEPT;
    } else {
      if (NIL_P(transcoded)) transcoded = rb_ary_new();
      path = rb_str_encode(path, rb_enc_from_encoding(rb_utf8_encoding()), 0, Qnil);
      rb_ary_push(transcoded, path);
      state[i] = FILE_KEPT_TRANSCODED;
    }
    size += packed_file_without_lines_size(path);
    kept++;
  }

  size_t file_count = st.touched.count + kept;
  VALUE event = rb_str_new(NULL, (long)size);
  uint8_t *start = (uint8_t *)RSTRING_PTR(event);
  uint8_t *out = start;
  *out++ = MAP_OF_FOUR;
  out = pack_bytes(out, TEST_SESSION_ID_KEY, sizeof(TEST_SESSION_ID_KEY));
  out = pack_bytes(out, packed_ids, suite_id_offset);
  out = pack_bytes(out, TEST_SUITE_ID_KEY, sizeof(TEST_SUITE_ID_KEY));
  out = pack_bytes(out, packed_ids + suite_id_offset, span_id_offset - suite_id_offset);
  out = pack_bytes(out, SPAN_ID_KEY, sizeof(SPAN_ID_KEY));
  out = pack_bytes(out, packed_ids + span_id_offset, ids_size - span_id_offset);
  out = pack_bytes(out, FILES_KEY, sizeof(FILES_KEY));
  out = pack_array_header(out, file_count);
  for (size_t i = 0; i < st.touched.count; i++) out = pack_file(out, &st.files[st.touched.items[i]]);
  long next_transcoded = 0;
  for (long i = 0; i < count; i++) {
    if (state[i] == FILE_KEPT) {
      out = pack_file_without_lines(out, i < listed ? RARRAY_AREF(files_without_lines, i) : source_file);
    } else if (state[i] == FILE_KEPT_TRANSCODED) {
      out = pack_file_without_lines(out, RARRAY_AREF(transcoded, next_transcoded++));
    }
  }
  rb_str_set_len(event, (long)(out - start));
  ALLOCV_END(state_buffer);
  RB_GC_GUARD(seen);
  RB_GC_GUARD(transcoded);
  return rb_ary_new_from_args(2, SIZET2NUM(file_count), event);
}

static VALUE line_collector_release(VALUE self, VALUE serial) {
  context_t *context = FIXNUM_P(serial) ? context_by_serial(FIX2LONG(serial)) : NULL;
  if (!context) return Qfalse;
  release_context(context);
  return Qtrue;
}

static VALUE bitmaps_hash(line_bitmap_t *(*select)(file_t *)) {
  VALUE result = rb_hash_new();
  for (size_t i = 0; i < st.file_count; i++) {
    line_bitmap_t *bitmap = select(&st.files[i]);
    uint32_t length = line_bitmap_used_length(bitmap);
    if (length) rb_hash_aset(result, st.files[i].path, rb_str_new((const char *)bitmap->bytes, length));
  }
  return result;
}

static line_bitmap_t *select_init(file_t *file) { return &file->init_lines; }
static line_bitmap_t *select_suite_setup(file_t *file) { return &file->suite_setup_lines; }
static line_bitmap_t *select_scratch(file_t *file) { return &file->scratch; }
static line_bitmap_t *select_initialisers_left(file_t *file) { return &file->initialisers_left; }

/* Puts each file's unowned lines in its scratch bitmap. */
static void fill_scratch_with_unowned_lines(void) {
  uint32_t epoch = ++st.epoch;
  for (size_t i = 0; i < st.file_count; i++) {
    file_t *file = &st.files[i];
    file->scratch_epoch = epoch;
    if (file->scratch.length) memset(file->scratch.bytes, 0, file->scratch.length);
  }
  for (size_t i = 0; i < st.unowned_hits.count; i++) {
    site_t *site = &st.sites[st.unowned_hits.items[i]];
    line_bitmap_set(&site_file(site)->scratch, site->line);
  }
}

/* Shared, in its three parts: init, suiteSetup, unowned. */
static VALUE line_collector_shared(VALUE self) {
  discover_loaded_code("shared");
  VALUE result = rb_hash_new();
  rb_hash_aset(result, rb_utf8_str_new_cstr("init"), bitmaps_hash(select_init));
  rb_hash_aset(result, rb_utf8_str_new_cstr("suiteSetup"), bitmaps_hash(select_suite_setup));
  fill_scratch_with_unowned_lines();
  rb_hash_aset(result, rb_utf8_str_new_cstr("unowned"), bitmaps_hash(select_scratch));
  return result;
}

/* ---- records written at exit ---------------------------------------------------- */

/* A part of a file's lines outside contexts. The unowned part is the scratch bitmap, after
 * fill_scratch_with_unowned_lines. */
static const line_bitmap_t *shared_part(const file_t *file, int part) {
  switch (part) {
    case SHARED_INIT:
      return &file->init_lines;
    case SHARED_SUITE_SETUP:
      return &file->suite_setup_lines;
    default:
      return &file->scratch;
  }
}

static void free_bitmaps(line_bitmap_t *bitmaps, size_t count) {
  for (size_t i = 0; i < count; i++) free(bitmaps[i].bytes);
  free(bitmaps);
}

/* The lines outside contexts now, as a record's baseline. */
static bool copy_shared_lines(exit_record_t *record) {
  size_t file_count = st.file_count;
  size_t bitmap_count = file_count * SHARED_PART_COUNT;
  line_bitmap_t *baseline = calloc(bitmap_count ? bitmap_count : 1, sizeof(line_bitmap_t));
  if (!baseline) {
    st.stats.allocation_failures++;
    return false;
  }
  fill_scratch_with_unowned_lines();
  for (size_t i = 0; i < file_count; i++) {
    for (int part = 0; part < SHARED_PART_COUNT; part++) {
      const line_bitmap_t *lines = shared_part(&st.files[i], part);
      uint32_t length = line_bitmap_used_length(lines);
      if (!length) continue;
      line_bitmap_t *copy = &baseline[i * SHARED_PART_COUNT + part];
      copy->bytes = malloc(length);
      if (!copy->bytes) {
        st.stats.allocation_failures++;
        free_bitmaps(baseline, bitmap_count);
        return false;
      }
      memcpy(copy->bytes, lines->bytes, length);
      copy->length = length;
    }
  }
  record->baseline = baseline;
  record->baseline_file_count = file_count;
  return true;
}

typedef struct {
  uint8_t *bytes;
  size_t length;
  size_t capacity;
  bool failed;
} byte_buffer_t;

/* Room for length more bytes at the end, or NULL once an allocation failed. */
static uint8_t *buffer_extend(byte_buffer_t *buffer, size_t length) {
  if (buffer->failed) return NULL;
  if (!grow((void **)&buffer->bytes, &buffer->capacity, buffer->length + length, 1)) {
    buffer->failed = true;
    return NULL;
  }
  uint8_t *out = buffer->bytes + buffer->length;
  buffer->length += length;
  return out;
}

static uint8_t *pack_uint32(uint8_t *out, uint32_t value) {
  for (int shift = 24; shift >= 0; shift -= 8) *out++ = (uint8_t)(value >> shift);
  return out;
}

/* A path and a bitmap, each as a 32-bit big-endian length and the bytes. */
static void buffer_add_file_lines(byte_buffer_t *buffer, const file_t *file, const uint8_t *bitmap, uint32_t length) {
  size_t path_length = (size_t)RSTRING_LEN(file->path);
  uint8_t *out = buffer_extend(buffer, 4 + path_length + 4 + length);
  if (!out) return;
  out = pack_uint32(out, (uint32_t)path_length);
  out = pack_bytes(out, RSTRING_PTR(file->path), path_length);
  out = pack_uint32(out, length);
  pack_bytes(out, bitmap, length);
}

/* Every line outside contexts: the parts in order, each in the order of the file table. */
static void buffer_add_shared_lines(byte_buffer_t *buffer) {
  for (int part = 0; part < SHARED_PART_COUNT; part++) {
    if (part == SHARED_UNOWNED) fill_scratch_with_unowned_lines();
    for (size_t i = 0; i < st.file_count; i++) {
      const line_bitmap_t *lines = shared_part(&st.files[i], part);
      uint32_t length = line_bitmap_used_length(lines);
      if (length) buffer_add_file_lines(buffer, &st.files[i], lines->bytes, length);
    }
  }
}

/* The lines outside contexts that the baseline lacks: per file, the union over the parts of
 * the part's lines minus the baseline's, at the length of the longest such part, with files
 * in the order in which they first have such lines. */
static void buffer_add_shared_lines_since(byte_buffer_t *buffer, const exit_record_t *record) {
  size_t file_count = st.file_count;
  line_bitmap_t *added = calloc(file_count ? file_count : 1, sizeof(line_bitmap_t));
  uint32_t *order = malloc((file_count ? file_count : 1) * sizeof(uint32_t));
  size_t order_count = 0;
  if (!added || !order) {
    st.stats.allocation_failures++;
    buffer->failed = true;
  }
  for (int part = 0; part < SHARED_PART_COUNT && !buffer->failed; part++) {
    if (part == SHARED_UNOWNED) fill_scratch_with_unowned_lines();
    for (size_t i = 0; i < file_count && !buffer->failed; i++) {
      const line_bitmap_t *lines = shared_part(&st.files[i], part);
      uint32_t length = line_bitmap_used_length(lines);
      const line_bitmap_t *before =
          i < record->baseline_file_count ? &record->baseline[i * SHARED_PART_COUNT + part] : NULL;
      uint32_t before_length = before ? before->length : 0;
      bool any = false;
      for (uint32_t byte = 0; byte < length && !any; byte++) {
        any = (lines->bytes[byte] & (byte < before_length ? (uint8_t)~before->bytes[byte] : 0xff)) != 0;
      }
      if (!any) continue;

      line_bitmap_t *target = &added[i];
      if (target->length == 0) order[order_count++] = (uint32_t)i;
      if (length > target->length) {
        uint8_t *grown = realloc(target->bytes, length);
        if (!grown) {
          st.stats.allocation_failures++;
          buffer->failed = true;
          break;
        }
        memset(grown + target->length, 0, length - target->length);
        target->bytes = grown;
        target->length = length;
      }
      for (uint32_t byte = 0; byte < length; byte++) {
        target->bytes[byte] |= lines->bytes[byte] & (byte < before_length ? (uint8_t)~before->bytes[byte] : 0xff);
      }
    }
  }
  for (size_t k = 0; k < order_count && !buffer->failed; k++) {
    buffer_add_file_lines(buffer, &st.files[order[k]], added[order[k]].bytes, added[order[k]].length);
  }
  if (added) free_bitmaps(added, file_count);
  free(order);
}

static bool write_all(int fd, const uint8_t *bytes, size_t length) {
  while (length > 0) {
    ssize_t written = write(fd, bytes, length);
    if (written < 0) {
      if (errno == EINTR) continue;
      return false;
    }
    bytes += written;
    length -= (size_t)written;
  }
  return true;
}

/* Writes "<prefix>.<pid>.lines.tmp", then renames it, as File.binwrite and File.rename would. */
static void write_record_file(const exit_record_t *record, const uint8_t *bytes, size_t length) {
  size_t capacity = record->prefix_length + 48;
  char *path = malloc(capacity);
  char *temporary = malloc(capacity);
  if (path && temporary) {
    snprintf(path, capacity, "%s.%ld.lines", record->prefix, (long)getpid());
    snprintf(temporary, capacity, "%s.tmp", path);
    int fd = open(temporary, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0666);
    if (fd >= 0) {
      bool written = write_all(fd, bytes, length);
      if (close(fd) != 0) written = false;
      if (!written || rename(temporary, path) != 0) unlink(temporary);
    }
  }
  free(path);
  free(temporary);
}

/* As the record that LineCollector.coverage and LineCollector.shared give (see
 * ChildProcesses.decode_record). With release, the context is released, and closed without
 * close_open_context: no Ruby code runs any more, and syncing the event flags or arming
 * sites would touch the VM. Without it, the context stays open and keeps its lines. */
static void write_exit_record(const exit_record_t *record, bool release) {
  byte_buffer_t buffer = {0};
  uint32_t epoch = ++st.epoch;
  st.touched.count = 0;
  context_t *context = context_by_serial(record->serial);
  if (context) {
    add_context_lines(context, epoch);
    if (release) {
      if (context->open) {
        context->open = false;
        remove_open((size_t)(context - st.contexts));
      }
      release_closed_context(context);
    }
  }
  size_t packed_size = 0;
  for (size_t i = 0; i < st.touched.count; i++) {
    file_t *file = &st.files[st.touched.items[i]];
    line_bitmap_or(&file->scratch, &file->init_lines);
    packed_size += packed_file_size(file);
  }
  uint8_t *out = buffer_extend(&buffer, 4 + packed_size);
  if (out) {
    out = pack_uint32(out, (uint32_t)packed_size);
    for (size_t i = 0; i < st.touched.count; i++) out = pack_file(out, &st.files[st.touched.items[i]]);
  }
  if (record->baseline) {
    buffer_add_shared_lines_since(&buffer, record);
  } else {
    buffer_add_shared_lines(&buffer);
  }
  if (!buffer.failed) write_record_file(record, buffer.bytes, buffer.length);
  free(buffer.bytes);
}

/* Ruby runs the VM's exit hooks after every at_exit block and finalizer, while it frees the
 * VM, and a forked child inherits them. Ruby removes the event hooks right after the at_exit
 * blocks, so the records hold every line the collector saw, but none that a finalizer or the
 * ensure clause of a thread that the exit kills runs. The writer reads the collector's own
 * memory and the bytes of the file paths, which Ruby frees after the hooks, and allocates
 * with malloc only. The last record registered is written first, as at_exit blocks run. A
 * process that ends with exit! writes them before it ends (see exit_bang); one that is
 * killed with SIGKILL, or that crashes, writes none. */
static void write_exit_records(rb_vm_t *vm) {
  for (size_t i = st.exit_record_count; i > 0; i--) write_exit_record(&st.exit_records[i - 1], true);
}

/* ---- exit! ------------------------------------------------------------------ */

/* How long exit! may spend writing the records before the process ends without them. Writing a
 * record took at most 0.4 s on a machine with six runnable threads per CPU, and 20 ms for a
 * record of 30,000 files. */
#define EXIT_WRITE_DEADLINE_SECONDS 5

/* What the watchdog of one write in exit! needs. */
typedef struct {
  unsigned long write_number; /* the number of the write it guards */
  struct timespec deadline; /* on CLOCK_MONOTONIC */
  int status;
} exit_write_guard_t;

/* How many writes in exit! started, and the number of the last one that finished. */
static unsigned long exit_writes_started;
static unsigned long exit_writes_finished;

/* Sleeps until the deadline, then ends the process with the status exit! was given, unless its
 * write finished. It touches nothing of Ruby's, so it ends the process even while the writing
 * thread holds the GVL. It sleeps with nanosleep, as not every system has clock_nanosleep. */
static void *exit_write_watchdog(void *argument) {
  exit_write_guard_t *guard = argument;
  for (;;) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now) != 0) {
      struct timespec whole = {EXIT_WRITE_DEADLINE_SECONDS, 0};
      nanosleep(&whole, NULL);
      break;
    }
    time_t seconds = guard->deadline.tv_sec - now.tv_sec;
    long nanoseconds = guard->deadline.tv_nsec - now.tv_nsec;
    if (nanoseconds < 0) {
      seconds--;
      nanoseconds += 1000000000L;
    }
    if (seconds < 0 || (seconds == 0 && nanoseconds == 0)) break;
    struct timespec remaining = {seconds, nanoseconds};
    nanosleep(&remaining, NULL);
  }
  if (__atomic_load_n(&exit_writes_finished, __ATOMIC_SEQ_CST) < guard->write_number) _exit(guard->status);
  free(guard);
  return NULL;
}

/* The status exit! ends the process with, converted as Ruby converts it (exit_status_code in
 * process.c), with the same errors. */
static int exit_bang_status_of(VALUE argument) {
  if (argument == Qtrue) return EXIT_SUCCESS;
  if (argument == Qfalse) return EXIT_FAILURE;
  int status = NUM2INT(argument);
#if EXIT_SUCCESS != 0
  if (status == 0) status = EXIT_SUCCESS;
#endif
  return status;
}

/* The status Ruby's own exit! would give for no argument, true, false or an Integer that fits,
 * and EXIT_FAILURE otherwise. It raises nothing and calls no Ruby code. */
static int exit_bang_status_without_errors(int argc, VALUE *argv) {
  if (argc == 0 || argv[0] == Qfalse) return EXIT_FAILURE;
  if (argv[0] == Qtrue) return EXIT_SUCCESS;
  if (FIXNUM_P(argv[0])) {
    long status = FIX2LONG(argv[0]);
    if (status >= INT_MIN && status <= INT_MAX) return status == 0 ? EXIT_SUCCESS : (int)status;
  }
  return EXIT_FAILURE;
}

/* Writes the registered records now, as the VM's exit hook would, unless no watchdog can guard
 * the write: a blocked write must not keep the process from ending. The contexts stay open and
 * the records registered, so a process that carries on, because a stub of exit! returned or
 * exit! raised, writes them again when it exits. */
static void write_exit_records_in_exit_bang(int status) {
  exit_write_guard_t *guard = malloc(sizeof(exit_write_guard_t));
  if (!guard) {
    st.stats.allocation_failures++;
    return;
  }
  if (clock_gettime(CLOCK_MONOTONIC, &guard->deadline) != 0) {
    free(guard);
    return;
  }
  guard->deadline.tv_sec += EXIT_WRITE_DEADLINE_SECONDS;
  guard->status = status;
  unsigned long write_number = __atomic_add_fetch(&exit_writes_started, 1, __ATOMIC_SEQ_CST);
  guard->write_number = write_number;

  /* No signal reaches the watchdog, so the process's handlers never run on it. */
  sigset_t blocked, previous;
  sigfillset(&blocked);
  if (pthread_sigmask(SIG_SETMASK, &blocked, &previous) != 0) {
    free(guard);
    return;
  }
  pthread_t watchdog;
  int created = pthread_create(&watchdog, NULL, exit_write_watchdog, guard);
  pthread_sigmask(SIG_SETMASK, &previous, NULL);
  if (created != 0) {
    free(guard);
    return;
  }
  pthread_detach(watchdog);

  for (size_t i = st.exit_record_count; i > 0; i--) write_exit_record(&st.exit_records[i - 1], false);
  __atomic_store_n(&exit_writes_finished, write_number, __ATOMIC_SEQ_CST);
}

/* exit! as Ruby defines it (rb_f_exit_bang in process.c), except that it writes the registered
 * records first: exit! ends the process with _exit, which skips the VM's exit hooks. Where code
 * had patched exit! before the collector replaced it (see hook_exit_bang), it writes the
 * records, then calls that patch with the same arguments and block, and returns what it
 * returns. */
static VALUE exit_bang(int which, int argc, VALUE *argv, VALUE self) {
  VALUE replaced = st.exit_bang_replaced[which];
  if (!RTEST(replaced)) {
    int status = EXIT_FAILURE;
    if (rb_check_arity(argc, 0, 1) == 1) status = exit_bang_status_of(argv[0]);
    if (st.exit_record_count > 0) write_exit_records_in_exit_bang(status);
    _exit(status);
  }
  if (st.exit_record_count > 0) write_exit_records_in_exit_bang(exit_bang_status_without_errors(argc, argv));
  VALUE buffer;
  VALUE *arguments = ALLOCV_N(VALUE, buffer, argc + 1);
  arguments[0] = self;
  for (int i = 0; i < argc; i++) arguments[i + 1] = argv[i];
  VALUE block = rb_block_given_p() ? rb_block_proc() : Qnil;
  VALUE result = rb_funcall_with_block_kw(replaced, rb_intern("bind_call"), argc + 1, arguments, block,
                                          RB_PASS_CALLED_KEYWORDS);
  ALLOCV_END(buffer);
  return result;
}

static VALUE exit_bang_of_kernel_instances(int argc, VALUE *argv, VALUE self) {
  return exit_bang(EXIT_BANG_OF_KERNEL_INSTANCES, argc, argv, self);
}

static VALUE exit_bang_of_kernel(int argc, VALUE *argv, VALUE self) {
  return exit_bang(EXIT_BANG_OF_KERNEL, argc, argv, self);
}

static VALUE exit_bang_of_process(int argc, VALUE *argv, VALUE self) {
  return exit_bang(EXIT_BANG_OF_PROCESS, argc, argv, self);
}

/* The class or module whose own method table holds each exit! that the collector replaces. */
static VALUE exit_bang_owner(int which) {
  switch (which) {
    case EXIT_BANG_OF_KERNEL_INSTANCES:
      return rb_mKernel;
    case EXIT_BANG_OF_KERNEL:
      return rb_singleton_class(rb_mKernel);
    default:
      return rb_singleton_class(rb_mProcess);
  }
}

/* Replaces the exit! in the owner's own method table, not in a module prepended to it, with the
 * same visibility, and keeps what it replaced unless that is Ruby's own: a C function, which
 * has no source location. */
static VALUE replace_exit_bang(VALUE which_value) {
  int which = FIX2INT(which_value);
  VALUE owner = exit_bang_owner(which);
  VALUE name = ID2SYM(rb_intern("exit!"));
  VALUE method = rb_funcall(owner, rb_intern("instance_method"), 1, name);
  while (!NIL_P(method) && rb_funcall(method, rb_intern("owner"), 0) != owner) {
    method = rb_funcall(method, rb_intern("super_method"), 0);
  }
  if (NIL_P(method)) return Qnil;

  bool is_public = RTEST(rb_funcall(owner, rb_intern("public_method_defined?"), 2, name, Qfalse));
  bool is_protected = !is_public && RTEST(rb_funcall(owner, rb_intern("protected_method_defined?"), 2, name, Qfalse));
  st.exit_bang_replaced[which] = NIL_P(rb_funcall(method, rb_intern("source_location"), 0)) ? Qfalse : method;
  VALUE (*function)(int, VALUE *, VALUE) = which == EXIT_BANG_OF_KERNEL_INSTANCES ? exit_bang_of_kernel_instances
                                           : which == EXIT_BANG_OF_KERNEL         ? exit_bang_of_kernel
                                                                                  : exit_bang_of_process;
  if (is_public) {
    rb_define_method(owner, "exit!", function, -1);
  } else if (is_protected) {
    rb_define_protected_method(owner, "exit!", function, -1);
  } else {
    rb_define_private_method(owner, "exit!", function, -1);
  }
  return Qnil;
}

/* Replaces exit! where Ruby defines it, with the same visibility: Kernel#exit!, which is
 * private, Kernel.exit! and Process.exit!. Prepending to Kernel instead would move Kernel's
 * methods to an origin class, and Ruby 3.3 and 3.4 abort when that happens before YJIT looks
 * them up at boot, as it does when RubyGems loads the bootstrap. Only a process that
 * registers a record replaces them: a forked or started child of a test. A forked child
 * inherits what the test process defined, such as a stub of exit!, which then runs after the
 * write. An error from the lookups or from a method_added hook leaves that exit! as it is. */
static void hook_exit_bang(void) {
  VALUE verbose = ruby_verbose;
  ruby_verbose = Qnil; /* no "method redefined" warning */
  for (int which = 0; which < EXIT_BANG_COUNT; which++) {
    int state = 0;
    rb_protect(replace_exit_bang, INT2FIX(which), &state);
    if (state) rb_set_errinfo(Qnil);
  }
  ruby_verbose = verbose;
}

/* Registers the record of a context, written to "<prefix>.<pid>.lines" when the process
 * exits, or ends with exit!. With shared_since_now, the record holds only the lines outside
 * contexts added from now on. Returns false when nothing was registered. */
static VALUE line_collector_write_record_at_exit(VALUE self, VALUE prefix, VALUE serial, VALUE shared_since_now) {
  if (!RB_TYPE_P(prefix, T_STRING) || !FIXNUM_P(serial)) return Qfalse;
  size_t prefix_length = (size_t)RSTRING_LEN(prefix);
  if (memchr(RSTRING_PTR(prefix), 0, prefix_length)) return Qfalse;
  prepare_state("record");
  /* Before the record copies the lines outside contexts, which the credit adds to. */
  discover_loaded_code("record");
  if (!st.exit_bang_hooked) {
    hook_exit_bang();
    st.exit_bang_hooked = true;
  }
  size_t capacity = st.exit_record_capacity;
  if (!grow((void **)&st.exit_records, &capacity, st.exit_record_count + 1, sizeof(exit_record_t))) return Qfalse;
  st.exit_record_capacity = capacity;

  exit_record_t record = {.prefix = malloc(prefix_length + 1), .prefix_length = prefix_length, .serial = FIX2LONG(serial)};
  if (!record.prefix) {
    st.stats.allocation_failures++;
    return Qfalse;
  }
  memcpy(record.prefix, RSTRING_PTR(prefix), prefix_length);
  record.prefix[prefix_length] = '\0';
  if (RTEST(shared_since_now) && !copy_shared_lines(&record)) {
    free(record.prefix);
    return Qfalse;
  }
  if (!st.exit_hook_registered) {
    ruby_vm_at_exit(write_exit_records);
    st.exit_hook_registered = true;
  }
  st.exit_records[st.exit_record_count++] = record;
  return Qtrue;
}

/* ---- start and stop --------------------------------------------------------- */

/* On a start after a stop: iseqs armed before the stop trap again, except for the
 * initialiser lines already recorded. */
static void rearm_known_sites(void) {
  for (size_t i = 0; i < st.site_count; i++) {
    site_t *site = &st.sites[i];
    if ((site->flags & SITE_INIT) && (site->flags & SITE_INIT_SEEN)) continue;
    arm(site);
  }
}

static VALUE line_collector_start(VALUE self, VALUE root, VALUE ignored_paths) {
  if (st.started) return Qtrue;
  Check_Type(root, T_STRING);
  Check_Type(ignored_paths, T_ARRAY);

  prepare_state("start");
  read_start_mode();
  if (public_line_fallback && public_line_p()) {
    if (observer_hook_p(current_ec())) {
      fallback_reason = "global line or thread hook at the start";
    } else if (yjit_enabled()) {
      fallback_reason = "YJIT on at the start";
    }
    if (fallback_reason) {
      start_mode = START_FULL;
      trap_event = TRAP_EVENT;
    }
  }
  log_start_mode();
  switch (start_mode) {
    case START_RETURN:
      return Qtrue;
    case START_TRACE_SET_ALL:
      rb_iseq_trace_set_all(trap_event);
      return Qtrue;
    case START_HOOK_ONLY:
      rb_add_event_hook2((rb_event_hook_func_t)on_diag_noop, trap_event, Qnil, HOOK_FLAGS);
      rb_remove_event_hook((rb_event_hook_func_t)on_diag_noop);
      return Qtrue;
    case START_WALK_ONLY: {
      heap_counts_t counts = {0};
      rb_objspace_each_objects(count_heap, &counts);
      diag_log("walk objects=%lu iseqs=%lu callcaches=%lu", counts.objects, counts.iseqs, counts.callcaches);
      return Qtrue;
    }
    default:
      break;
  }

  VALUE normalized_root = rb_str_dup(root);
  if (RSTRING_LEN(normalized_root) == 0 || RSTRING_PTR(normalized_root)[RSTRING_LEN(normalized_root) - 1] != '/') {
    rb_str_cat_cstr(normalized_root, "/");
  }
  st.root = rb_obj_freeze(normalized_root);
  st.ignored_paths = rb_obj_freeze(rb_ary_dup(ignored_paths));
  st.path_cache = rb_hash_new();
  st.started = true;

  double started_at = now_seconds();
  /* Enabling an iseq event for the first time makes the VM discard JIT code compiled
   * without trace instructions. */
  if (!local_traps_p() && start_mode != START_LAZY) {
    rb_add_event_hook2((rb_event_hook_func_t)on_event, trap_event, Qnil, HOOK_FLAGS);
    st.trap_hook_installed = true;
  }
  if (local_traps_p() || start_mode == START_LAZY || !add_compile_event_to_trap_hook()) {
    rb_add_event_hook2((rb_event_hook_func_t)on_script_compiled, RUBY_EVENT_SCRIPT_COMPILED, Qnil, HOOK_FLAGS);
    st.compile_hook_installed = true;
  }
  if (start_mode == START_LAZY) {
    /* Tests live in repository files, so no test runs before one compiles. Repository files
     * loaded before the start, such as a version file a gemspec requires, are armed and
     * credited when the first repository file compiles. */
    diag_log("lazy-deferred repository_feature_loaded=%d", repository_feature_loaded(false) ? 1 : 0);
    st.stats.discovery_seconds = now_seconds() - started_at;
    return Qtrue;
  }
  watch_ractors();

  /* YJIT guards wait for the first context: until then every site still traps on its
   * first execution, which YJIT cannot compile past. */
  if (st.site_count > 0) {
    VALUE gc_was_disabled = rb_gc_disable();
    rearm_known_sites();
    if (gc_was_disabled == Qfalse) rb_gc_enable();
  }
  st.stats.discovery_seconds = now_seconds() - started_at;
  plan_discovery();
  return Qtrue;
}

static VALUE line_collector_stop(VALUE self) {
  if (!st.started) return Qfalse;
  if (st.trap_hook_installed) {
    rb_remove_event_hook((rb_event_hook_func_t)on_event);
    st.trap_hook_installed = false;
  }
  if (st.compile_hook_installed) {
    rb_remove_event_hook((rb_event_hook_func_t)on_script_compiled);
    st.compile_hook_installed = false;
  }
  unwatch_ractors();
  for (size_t r = 0; r < st.record_count; r++) {
    const iseq_record_t *record = &st.records[r];
    for (uint32_t i = 0; i < record->site_count; i++) {
      site_t *site = &st.sites[record->first_site + i];
      if (site->flags & SITE_ENTRY_FLAGGED) {
        site->entry->events &= ~trap_event;
        site->flags &= ~SITE_ENTRY_FLAGGED;
      }
      site->flags &= ~(SITE_ARMED | SITE_DIRTY);
      if (!(site->flags & SITE_SHARED) || public_line_p()) untrace_if_unneeded(site, record->iseq);
    }
  }
  st.dirty.count = 0;
  lazy_armed = false;
  if (discovery_pending) {
    discovery_pending = false;
    discovery_state = "stopped";
  }
  for (size_t i = 0; i < st.open_count; i++) st.contexts[st.open_contexts[i]].open = false;
  st.open_count = 0;
  st.started = false;
  return Qtrue;
}

static VALUE line_collector_stats(VALUE self) {
  look_up_vm_functions();
  VALUE result = rb_hash_new();
#define STAT(name, value) rb_hash_aset(result, ID2SYM(rb_intern(name)), value)
  STAT("prepared_by", prepared_by ? rb_str_new_cstr(prepared_by) : Qnil);
  STAT("discovery", discovery_state ? rb_str_new_cstr(discovery_state) : Qnil);
  STAT("sites", ULONG2NUM(st.site_count));
  STAT("iseqs", ULONG2NUM(st.record_count));
  STAT("files", ULONG2NUM(st.file_count));
  STAT("iseqs_skipped", ULONG2NUM(st.stats.iseqs_skipped));
  STAT("spare_branch_counters", ULONG2NUM(st.spare_counter_array_count));
  STAT("yjit_guarded", st.yjit_guarded ? Qtrue : Qfalse);
  STAT("gc_disable_no_rest", gc_disable_no_rest_function ? Qtrue : Qfalse);
  STAT("single_hook", st.trap_hook_installed && !st.compile_hook_installed ? Qtrue : Qfalse);
  STAT("guards", ULONG2NUM(st.guard_count));
  STAT("guard_repairs", ULONG2NUM(st.stats.guard_repairs));
  STAT("yjit_invalidations", ULONG2NUM(st.stats.yjit_invalidations));
  STAT("hook_calls", ULONG2NUM(st.stats.hook_calls));
  STAT("foreign_calls", ULONG2NUM(st.stats.foreign_calls));
  STAT("idle_calls", ULONG2NUM(st.stats.idle_calls));
  STAT("entry_aliases", ULONG2NUM(st.stats.entry_aliases));
  STAT("traps", ULONG2NUM(st.stats.traps));
  STAT("init_traps", ULONG2NUM(st.stats.init_traps));
  STAT("unowned_traps", ULONG2NUM(st.stats.unowned_traps));
  STAT("kept_armed", ULONG2NUM(st.stats.kept_armed));
  STAT("disarms", ULONG2NUM(st.stats.disarms));
  STAT("rearms", ULONG2NUM(st.stats.rearms));
  STAT("iseqs_scanned", ULONG2NUM(st.stats.iseqs_scanned));
  STAT("plain_encodings_known", ULONG2NUM(st.plain_known));
  STAT("allocation_failures", ULONG2NUM(st.stats.allocation_failures));
  STAT("event_flag_syncs", ULONG2NUM(st.stats.event_flag_syncs));
  STAT("gc_event_flag_syncs", ULONG2NUM(st.stats.gc_event_flag_syncs));
  STAT("ractor_seen", st.ractor_seen ? Qtrue : Qfalse);
  STAT("discovery_seconds", DBL2NUM(st.stats.discovery_seconds));
  STAT("loaded_files", ULONG2NUM(st.stats.loaded_files));
  STAT("loaded_file_failures", ULONG2NUM(st.stats.loaded_file_failures));
  STAT("loaded_files_with_branches", ULONG2NUM(st.stats.loaded_files_with_branches));
  STAT("loaded_lines_credited", ULONG2NUM(st.stats.loaded_lines_credited));
  STAT("loaded_lines_left", ULONG2NUM(st.stats.loaded_lines_left));
  STAT("loaded_lines_left_by_file", bitmaps_hash(select_initialisers_left));
  STAT("loaded_files_seconds", DBL2NUM(st.stats.loaded_files_seconds));
  unsigned long unknown = 0, shared = 0, init = 0;
  for (size_t i = 0; i < st.site_count; i++) {
    if (st.sites[i].flags & SITE_PLAIN_UNKNOWN) unknown++;
    if (st.sites[i].flags & SITE_SHARED) shared++;
    if (st.sites[i].flags & SITE_INIT) init++;
  }
  STAT("plain_unknown_sites", ULONG2NUM(unknown));
  STAT("shared_sites", ULONG2NUM(shared));
  STAT("init_sites", ULONG2NUM(init));
  read_start_mode();
  STAT("start_mode", rb_str_new_cstr(start_mode_names[start_mode]));
  STAT("local_trap_points", ULONG2NUM(local_trap_stats.points));
  STAT("local_trap_failures", ULONG2NUM(local_trap_stats.failures));
  STAT("local_trap_put_back", ULONG2NUM(local_trap_stats.put_back));
  STAT("lazy_armed", lazy_armed ? Qtrue : Qfalse);
  STAT("public_line_fallback", public_line_fallback ? Qtrue : Qfalse);
  STAT("fallback_reason", fallback_reason ? rb_str_new_cstr(fallback_reason) : Qnil);
  STAT("fallback_seconds", DBL2NUM(fallback_seconds));
#undef STAT
  return result;
}

static VALUE supported_p(VALUE self) { return Qtrue; }

/* The early arm (diagnostic): sets the VM's flag of enabled iseq events, as the first global
 * hook for the trap event does, while the heap is still small. */
static VALUE line_collector_diag_set_trap_flag(VALUE self) {
  rb_add_event_hook2((rb_event_hook_func_t)on_diag_noop, TRAP_EVENT, Qnil, HOOK_FLAGS);
  rb_remove_event_hook((rb_event_hook_func_t)on_diag_noop);
  diag_log("early-flag");
  return Qtrue;
}

/* Whether the collector can keep repository code out of YJIT in this Ruby. False also
 * when Ruby is built without YJIT. */
static VALUE yjit_supported_p(VALUE self) {
  look_up_vm_functions();
#if RUBY_API_VERSION_MAJOR == 3 && RUBY_API_VERSION_MINOR < 3
  bool found = yjit_enabled_function != NULL;
#else
  bool found = yjit_enabled_variable != NULL;
#endif
  return found && yjit_invalidate_all ? Qtrue : Qfalse;
}

/* ---- GC ------------------------------------------------------------------- */

static void state_mark(void *unused) {
  rb_gc_mark(st.root);
  rb_gc_mark(st.ignored_paths);
  rb_gc_mark(st.path_cache);
  rb_gc_mark(st.files_by_path);
  rb_gc_mark(st.compile_options);
  for (int i = 0; i < EXIT_BANG_COUNT; i++) rb_gc_mark(st.exit_bang_replaced[i]);
  for (size_t i = 0; i < st.file_count; i++) rb_gc_mark(st.files[i].path);
  /* Pins every armed iseq: sites point into their instruction buffers. */
  for (size_t i = 0; i < st.record_count; i++) rb_gc_mark((VALUE)st.records[i].iseq);
  for (size_t i = 0; i < st.spare_counter_array_count; i++) rb_gc_mark(st.spare_counter_arrays[i]);
}

static const rb_data_type_t state_type = {
    .wrap_struct_name = "Datadog::CI::TestImpactAnalysis::Coverage::LineCollector state",
    .function = {.dmark = state_mark, .dfree = NULL, .dsize = NULL},
    .flags = RUBY_TYPED_FREE_IMMEDIATELY,
};

static void prepare_state(const char *caller) {
  if (prepared_by) return;
  prepared_by = caller;
  look_up_vm_functions();
  st.root = Qnil;
  st.ignored_paths = Qnil;
  st.path_cache = Qnil;
  st.spare_counters = st_init_numtable();
#if RUBY_API_VERSION_MAJOR < 4
  gc_state_key = ID2SYM(rb_intern("state"));
  gc_state_none = ID2SYM(rb_intern("none"));
#endif

  state_holder = TypedData_Wrap_Struct(rb_cObject, &state_type, &st);
  rb_gc_register_mark_object(state_holder);
  local_trap_points = rb_ary_new();
  rb_gc_register_mark_object(local_trap_points);
  id_enable = rb_intern("enable");
  sym_target = ID2SYM(rb_intern("target"));

  st.files_by_path = rb_hash_new();
  /* Ruby's Coverage must not see the files the collector compiles. */
  st.compile_options = rb_hash_new();
  rb_hash_aset(st.compile_options, ID2SYM(rb_intern("coverage_enabled")), Qfalse);
  rb_obj_freeze(st.compile_options);
  id_compile = rb_intern("compile");
  ID instruction_names = rb_intern("INSTRUCTION_NAMES");
  VALUE names = rb_const_defined(rb_cRubyVM, instruction_names) ? rb_const_get(rb_cRubyVM, instruction_names) : Qnil;
  for (long i = 0; RB_TYPE_P(names, T_ARRAY) && i < RARRAY_LEN(names); i++) {
    VALUE name = RARRAY_AREF(names, i);
    if (!RB_TYPE_P(name, T_STRING) || RSTRING_LEN(name) != 5) continue;
    if (memcmp(RSTRING_PTR(name), "leave", 5) == 0) insn_leave = i;
    if (memcmp(RSTRING_PTR(name), "throw", 5) == 0) insn_throw = i;
  }
}

void Init_dd_ci_line_coverage(void) {
  VALUE mDatadog = rb_define_module("Datadog");
  VALUE mCI = rb_define_module_under(mDatadog, "CI");
  VALUE mTIA = rb_define_module_under(mCI, "TestImpactAnalysis");
  VALUE mCoverage = rb_define_module_under(mTIA, "Coverage");
  VALUE mLineCollector = rb_define_module_under(mCoverage, "LineCollector");

  st.context_key = ID2SYM(rb_intern("__datadog_ci_coverage_context"));
  rb_define_const(mLineCollector, "CONTEXT_KEY", st.context_key);
  rb_define_const(mLineCollector, "EXIT_WRITE_DEADLINE_SECONDS", INT2FIX(EXIT_WRITE_DEADLINE_SECONDS));
  rb_define_singleton_method(mLineCollector, "supported?", supported_p, 0);
  rb_define_singleton_method(mLineCollector, "yjit_supported?", yjit_supported_p, 0);
  rb_define_singleton_method(mLineCollector, "start", line_collector_start, 2);
  rb_define_singleton_method(mLineCollector, "stop", line_collector_stop, 0);
  rb_define_singleton_method(mLineCollector, "open_context", line_collector_open_context, -1);
  rb_define_singleton_method(mLineCollector, "close_context", line_collector_close_context, 1);
  rb_define_singleton_method(mLineCollector, "coverage", line_collector_coverage, 2);
  rb_define_singleton_method(mLineCollector, "coverage_event", line_collector_coverage_event, 7);
  rb_define_singleton_method(mLineCollector, "release", line_collector_release, 1);
  rb_define_singleton_method(mLineCollector, "shared", line_collector_shared, 0);
  rb_define_singleton_method(mLineCollector, "write_record_at_exit", line_collector_write_record_at_exit, 3);
  rb_define_singleton_method(mLineCollector, "stats", line_collector_stats, 0);
  rb_define_singleton_method(mLineCollector, "diag_set_trap_flag", line_collector_diag_set_trap_flag, 0);
}

#endif
