#include <elf.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define DEFAULT_OLD_SYM "AIBinder_Class_define"
#define DEFAULT_NEW_SYM "VTEE_Binder_Cls_defin"
#define DEFAULT_SHIM_SO "libvtee_hal_shim.so"

static uint8_t *read_all(const char *path, size_t *sz_out) {
    FILE *fp = fopen(path, "rb");
    if (!fp) return NULL;
    if (fseek(fp, 0, SEEK_END) != 0) { fclose(fp); return NULL; }
    long sz = ftell(fp);
    if (sz <= 0 || sz > 64 * 1024 * 1024) { fclose(fp); return NULL; }
    rewind(fp);
    uint8_t *buf = (uint8_t *)malloc((size_t)sz);
    if (!buf) { fclose(fp); return NULL; }
    if (fread(buf, 1, (size_t)sz, fp) != (size_t)sz) {
        free(buf);
        fclose(fp);
        return NULL;
    }
    fclose(fp);
    *sz_out = (size_t)sz;
    return buf;
}

static int find_exact_cstr(const uint8_t *tab, size_t tab_sz, const char *needle, size_t *off_out, int *count_out) {
    size_t nlen = strlen(needle);
    int count = 0;
    size_t first = 0;
    size_t i = 0;
    while (i < tab_sz) {
        size_t s = i;
        while (i < tab_sz && tab[i] != 0) i++;
        size_t slen = i - s;
        if (i < tab_sz && slen == nlen && memcmp(tab + s, needle, nlen) == 0) {
            if (count == 0) first = s;
            count++;
        }
        i++;
    }
    if (off_out) *off_out = first;
    if (count_out) *count_out = count;
    return count;
}

static int range_is_zero(const uint8_t *buf, size_t off, size_t len, size_t fsz) {
    if (off > fsz || len > fsz - off) return 0;
    for (size_t i = 0; i < len; i++) {
        if (buf[off + i] != 0) return 0;
    }
    return 1;
}

static void usage(const char *prog) {
    fprintf(stderr,
            "Usage:\n"
            "  %s <in.so> <out.so> [old_sym new_sym [shim_so]]\n"
            "  %s --check <in.so> [old_sym new_sym [shim_so]]\n",
            prog, prog);
}

int main(int argc, char **argv) {
    int check_only = 0;
    int argi = 1;
    if (argi < argc && strcmp(argv[argi], "--check") == 0) {
        check_only = 1;
        argi++;
    }

    const char *in_path = NULL;
    const char *out_path = NULL;
    const char *old_sym = DEFAULT_OLD_SYM;
    const char *new_sym = DEFAULT_NEW_SYM;
    const char *shim_so = DEFAULT_SHIM_SO;

    int rem = argc - argi;
    if (check_only) {
        if (rem < 1 || rem > 4) { usage(argv[0]); return 2; }
        in_path = argv[argi];
        if (rem >= 3) { old_sym = argv[argi + 1]; new_sym = argv[argi + 2]; }
        if (rem == 4) { shim_so = argv[argi + 3]; }
    } else {
        if (rem < 2 || rem > 5) { usage(argv[0]); return 2; }
        in_path = argv[argi];
        out_path = argv[argi + 1];
        if (rem >= 4) { old_sym = argv[argi + 2]; new_sym = argv[argi + 3]; }
        if (rem == 5) { shim_so = argv[argi + 4]; }
    }

    size_t old_len = strlen(old_sym);
    size_t new_len = strlen(new_sym);
    size_t shim_len = strlen(shim_so);
    if (old_len == 0 || old_len != new_len || shim_len == 0 || shim_len > 60) {
        fprintf(stderr, "ERROR: invalid symbol or shim name lengths\n");
        return 2;
    }

    size_t fsz = 0;
    uint8_t *data = read_all(in_path, &fsz);
    if (!data) {
        fprintf(stderr, "ERROR: cannot read %s: %s\n", in_path, strerror(errno));
        return 1;
    }

    if (fsz < sizeof(Elf64_Ehdr)) {
        fprintf(stderr, "ERROR: file too small\n");
        free(data);
        return 1;
    }

    Elf64_Ehdr eh;
    memcpy(&eh, data, sizeof(eh));
    if (memcmp(eh.e_ident, ELFMAG, SELFMAG) != 0 ||
        eh.e_ident[EI_CLASS] != ELFCLASS64 ||
        eh.e_ident[EI_DATA] != ELFDATA2LSB ||
        eh.e_machine != EM_AARCH64) {
        fprintf(stderr, "ERROR: expected 64-bit little-endian EM_AARCH64 ELF\n");
        free(data);
        return 1;
    }

    if (eh.e_phentsize < sizeof(Elf64_Phdr) || eh.e_shentsize < sizeof(Elf64_Shdr) ||
        eh.e_phoff > fsz || (size_t)eh.e_phnum * eh.e_phentsize > fsz - eh.e_phoff ||
        eh.e_shoff > fsz || (size_t)eh.e_shnum * eh.e_shentsize > fsz - eh.e_shoff ||
        eh.e_shstrndx >= eh.e_shnum) {
        fprintf(stderr, "ERROR: malformed ELF header tables\n");
        free(data);
        return 1;
    }

    Elf64_Shdr shstr_sh;
    memcpy(&shstr_sh, data + eh.e_shoff + (size_t)eh.e_shstrndx * eh.e_shentsize, sizeof(shstr_sh));
    if (shstr_sh.sh_offset > fsz || shstr_sh.sh_size > fsz - shstr_sh.sh_offset) {
        fprintf(stderr, "ERROR: invalid shstrtab\n");
        free(data);
        return 1;
    }

    int idx_dynstr = -1, idx_dynsym = -1, idx_versym = -1, idx_gnuhash = -1, idx_dynamic = -1;
    for (uint16_t i = 0; i < eh.e_shnum; i++) {
        Elf64_Shdr sh;
        memcpy(&sh, data + eh.e_shoff + (size_t)i * eh.e_shentsize, sizeof(sh));
        if (sh.sh_name >= shstr_sh.sh_size) continue;
        const char *sname = (const char *)(data + shstr_sh.sh_offset + sh.sh_name);
        size_t maxn = shstr_sh.sh_size - sh.sh_name;
        if (strnlen(sname, maxn) == maxn) continue;
        if (strcmp(sname, ".dynstr") == 0) idx_dynstr = i;
        else if (strcmp(sname, ".dynsym") == 0) idx_dynsym = i;
        else if (strcmp(sname, ".gnu.version") == 0) idx_versym = i;
        else if (strcmp(sname, ".gnu.hash") == 0) idx_gnuhash = i;
        else if (strcmp(sname, ".dynamic") == 0) idx_dynamic = i;
    }

    if (idx_dynstr < 0 || idx_dynsym < 0 || idx_dynamic < 0) {
        fprintf(stderr, "ERROR: missing required sections (.dynstr/.dynsym/.dynamic)\n");
        free(data);
        return 1;
    }

    Elf64_Shdr sh_dynstr, sh_dynsym, sh_dynamic, sh_versym, sh_gnuhash;
    memcpy(&sh_dynstr, data + eh.e_shoff + (size_t)idx_dynstr * eh.e_shentsize, sizeof(sh_dynstr));
    memcpy(&sh_dynsym, data + eh.e_shoff + (size_t)idx_dynsym * eh.e_shentsize, sizeof(sh_dynsym));
    memcpy(&sh_dynamic, data + eh.e_shoff + (size_t)idx_dynamic * eh.e_shentsize, sizeof(sh_dynamic));
    memset(&sh_versym, 0, sizeof(sh_versym));
    memset(&sh_gnuhash, 0, sizeof(sh_gnuhash));
    if (idx_versym >= 0) {
        memcpy(&sh_versym, data + eh.e_shoff + (size_t)idx_versym * eh.e_shentsize, sizeof(sh_versym));
    }
    if (idx_gnuhash >= 0) {
        memcpy(&sh_gnuhash, data + eh.e_shoff + (size_t)idx_gnuhash * eh.e_shentsize, sizeof(sh_gnuhash));
    }

    if (sh_dynstr.sh_offset > fsz || sh_dynstr.sh_size > fsz - sh_dynstr.sh_offset ||
        sh_dynsym.sh_offset > fsz || sh_dynsym.sh_size > fsz - sh_dynsym.sh_offset ||
        sh_dynamic.sh_offset > fsz || sh_dynamic.sh_size > fsz - sh_dynamic.sh_offset ||
        sh_dynsym.sh_entsize < sizeof(Elf64_Sym)) {
        fprintf(stderr, "ERROR: section bounds invalid\n");
        free(data);
        return 1;
    }

    int already_cnt = 0;
    find_exact_cstr(data + sh_dynstr.sh_offset, sh_dynstr.sh_size, new_sym, NULL, &already_cnt);
    if (already_cnt > 0) {
        printf("ALREADY_PATCHED %s (%s present)\n", in_path, new_sym);
        free(data);
        return 3;
    }

    size_t rel_name_off = 0;
    int old_cnt = 0;
    find_exact_cstr(data + sh_dynstr.sh_offset, sh_dynstr.sh_size, old_sym, &rel_name_off, &old_cnt);
    if (old_cnt != 1) {
        fprintf(stderr, "ERROR: expected 1 occurrence of %s in .dynstr, found %d\n", old_sym, old_cnt);
        free(data);
        return 1;
    }

    uint32_t gnu_hash_symoffset = UINT32_MAX;
    if (idx_gnuhash >= 0 && sh_gnuhash.sh_offset + 8 <= fsz) {
        memcpy(&gnu_hash_symoffset, data + sh_gnuhash.sh_offset + 4, 4);
    }

    size_t num_syms = sh_dynsym.sh_size / sh_dynsym.sh_entsize;
    int sym_idx = -1;
    for (size_t i = 0; i < num_syms; i++) {
        Elf64_Sym sym;
        memcpy(&sym, data + sh_dynsym.sh_offset + i * sh_dynsym.sh_entsize, sizeof(sym));
        if (sym.st_name == rel_name_off) {
            if (sym_idx >= 0) {
                fprintf(stderr, "ERROR: multiple .dynsym entries reference %s\n", old_sym);
                free(data);
                return 1;
            }
            if (sym.st_shndx != SHN_UNDEF) {
                fprintf(stderr, "ERROR: symbol %s (idx=%zu) is not SHN_UNDEF (shndx=%u)\n",
                        old_sym, i, sym.st_shndx);
                free(data);
                return 1;
            }
            if (i >= gnu_hash_symoffset) {
                fprintf(stderr, "ERROR: symbol idx=%zu >= gnu_hash symoffset=%u\n",
                        i, gnu_hash_symoffset);
                free(data);
                return 1;
            }
            sym_idx = (int)i;
        }
    }
    if (sym_idx < 0) {
        fprintf(stderr, "ERROR: no .dynsym entry found for %s\n", old_sym);
        free(data);
        return 1;
    }

    /* Redirect symbol name and clear version binding to VER_NDX_GLOBAL (1) */
    memcpy(data + sh_dynstr.sh_offset + rel_name_off, new_sym, new_len);
    if (idx_versym >= 0 && (size_t)sym_idx * 2 + 2 <= sh_versym.sh_size &&
        sh_versym.sh_offset + (size_t)sym_idx * 2 + 2 <= fsz) {
        uint16_t ver_global = 1u;
        memcpy(data + sh_versym.sh_offset + (size_t)sym_idx * 2, &ver_global, 2);
    }

    /* Read existing .dynamic entries up to DT_NULL */
    size_t max_dyn = sh_dynamic.sh_size / sizeof(Elf64_Dyn);
    Elf64_Dyn *dyn_entries = (Elf64_Dyn *)calloc(max_dyn + 2, sizeof(Elf64_Dyn));
    if (!dyn_entries) {
        free(data);
        return 1;
    }

    size_t used_dyn = 0;
    int saw_null = 0;
    int already_needed = 0;
    for (size_t i = 0; i < max_dyn; i++) {
        Elf64_Dyn d;
        memcpy(&d, data + sh_dynamic.sh_offset + i * sizeof(Elf64_Dyn), sizeof(d));
        if (d.d_tag == DT_NEEDED && d.d_un.d_val < sh_dynstr.sh_size) {
            const char *s = (const char *)(data + sh_dynstr.sh_offset + d.d_un.d_val);
            if (strcmp(s, shim_so) == 0) already_needed = 1;
        }
        dyn_entries[used_dyn++] = d;
        if (d.d_tag == DT_NULL) {
            saw_null = 1;
            break;
        }
    }
    if (!saw_null) {
        fprintf(stderr, "ERROR: DT_NULL not found in .dynamic\n");
        free(dyn_entries);
        free(data);
        return 1;
    }

    const char *mode_desc = "reuse_needed";
    size_t final_dyn_off = sh_dynamic.sh_offset;
    size_t final_strsz = sh_dynstr.sh_size;
    size_t shim_str_off = 0;

    if (!already_needed) {
        int ph_l1 = -1, ph_l3 = -1, ph_dyn = -1, ph_relro = -1;
        for (uint16_t i = 0; i < eh.e_phnum; i++) {
            Elf64_Phdr ph;
            memcpy(&ph, data + eh.e_phoff + (size_t)i * eh.e_phentsize, sizeof(ph));
            if (ph.p_type == PT_LOAD && ph.p_offset == 0) ph_l1 = i;
            else if (ph.p_type == PT_LOAD && ph.p_offset <= sh_dynamic.sh_offset &&
                     sh_dynamic.sh_offset < ph.p_offset + ph.p_filesz) ph_l3 = i;
            else if (ph.p_type == PT_DYNAMIC) ph_dyn = i;
            else if (ph.p_type == PT_GNU_RELRO) ph_relro = i;
        }
        if (ph_l1 < 0 || ph_l3 < 0 || ph_dyn < 0) {
            fprintf(stderr, "ERROR: failed to locate LOAD[1]/LOAD[3]/PT_DYNAMIC\n");
            free(dyn_entries);
            free(data);
            return 1;
        }

        Elf64_Phdr l1, l3, pdyn;
        memcpy(&l1, data + eh.e_phoff + (size_t)ph_l1 * eh.e_phentsize, sizeof(l1));
        memcpy(&l3, data + eh.e_phoff + (size_t)ph_l3 * eh.e_phentsize, sizeof(l3));
        memcpy(&pdyn, data + eh.e_phoff + (size_t)ph_dyn * eh.e_phentsize, sizeof(pdyn));

        if (l1.p_offset != 0 || l1.p_vaddr != 0 || l1.p_filesz != l1.p_memsz) {
            fprintf(stderr, "ERROR: unexpected LOAD[1] layout\n");
            free(dyn_entries);
            free(data);
            return 1;
        }

        size_t next_after_l1 = fsz;
        for (uint16_t i = 0; i < eh.e_phnum; i++) {
            Elf64_Phdr ph;
            memcpy(&ph, data + eh.e_phoff + (size_t)i * eh.e_phentsize, sizeof(ph));
            if (ph.p_type == PT_LOAD && ph.p_offset > l1.p_offset && ph.p_offset < next_after_l1) {
                next_after_l1 = ph.p_offset;
            }
        }

        shim_str_off = l1.p_filesz;
        size_t shim_pad = ((shim_len + 1u) + 15u) & ~15u;
        if (shim_pad < 32u) shim_pad = 32u;
        if (shim_str_off + shim_pad > next_after_l1 ||
            !range_is_zero(data, shim_str_off, shim_pad, fsz)) {
            fprintf(stderr, "ERROR: insufficient zero gap at end of LOAD[1] (off=0x%zx pad=%zu)\n",
                    shim_str_off, shim_pad);
            free(dyn_entries);
            free(data);
            return 1;
        }

        memcpy(data + shim_str_off, shim_so, shim_len + 1u);
        l1.p_filesz += shim_pad;
        l1.p_memsz += shim_pad;
        memcpy(data + eh.e_phoff + (size_t)ph_l1 * eh.e_phentsize, &l1, sizeof(l1));

        final_strsz = (shim_str_off - sh_dynstr.sh_offset) + shim_len + 1u;
        sh_dynstr.sh_size = final_strsz;
        memcpy(data + eh.e_shoff + (size_t)idx_dynstr * eh.e_shentsize, &sh_dynstr, sizeof(sh_dynstr));

        /* Update DT_STRSZ in copied entries and prepend DT_NEEDED(shim_so) */
        for (size_t i = 0; i < used_dyn; i++) {
            if (dyn_entries[i].d_tag == DT_STRSZ) {
                dyn_entries[i].d_un.d_val = final_strsz;
            }
        }
        memmove(dyn_entries + 1, dyn_entries, used_dyn * sizeof(Elf64_Dyn));
        dyn_entries[0].d_tag = DT_NEEDED;
        dyn_entries[0].d_un.d_val = shim_str_off - sh_dynstr.sh_offset;
        size_t new_cnt = used_dyn + 1u;
        size_t new_dyn_sz = new_cnt * sizeof(Elf64_Dyn);

        if (new_dyn_sz <= sh_dynamic.sh_size) {
            /* Path A: spare DT_NULL padding exists inside existing .dynamic */
            memcpy(data + sh_dynamic.sh_offset, dyn_entries, new_dyn_sz);
            mode_desc = "inplace_dynamic";
            final_dyn_off = sh_dynamic.sh_offset;
        } else {
            /* Compute next PT_LOAD boundary after LOAD[3] (both file offset and vaddr) */
            size_t next_after_l3_off = fsz;
            uint64_t next_after_l3_va = UINT64_MAX;
            for (uint16_t i = 0; i < eh.e_phnum; i++) {
                Elf64_Phdr ph;
                memcpy(&ph, data + eh.e_phoff + (size_t)i * eh.e_phentsize, sizeof(ph));
                if (ph.p_type == PT_LOAD && ph.p_offset > l3.p_offset && ph.p_offset < next_after_l3_off) {
                    next_after_l3_off = ph.p_offset;
                }
                if (ph.p_type == PT_LOAD && ph.p_vaddr > l3.p_vaddr && ph.p_vaddr < next_after_l3_va) {
                    next_after_l3_va = ph.p_vaddr;
                }
            }

            /* Path B: relocate .dynamic into LOAD[3]/RELRO zero gap (bumping page-aligned p_memsz if room before next PT_LOAD) */
            size_t new_dyn_off = (l3.p_offset + l3.p_filesz + 15u) & ~15u;
            size_t new_dyn_end = new_dyn_off + new_dyn_sz;
            size_t new_l3_fsz = new_dyn_end - l3.p_offset;
            size_t needed_l3_msz = (new_l3_fsz > l3.p_memsz)
                ? ((new_l3_fsz + 0xfffu) & ~(size_t)0xfffu)
                : (size_t)l3.p_memsz;

            if (l3.p_vaddr == l3.p_offset &&
                new_dyn_end <= next_after_l3_off &&
                l3.p_vaddr + needed_l3_msz <= next_after_l3_va &&
                range_is_zero(data, new_dyn_off, new_dyn_sz, fsz)) {
                memcpy(data + new_dyn_off, dyn_entries, new_dyn_sz);
                l3.p_filesz = new_l3_fsz;
                l3.p_memsz = needed_l3_msz;
                memcpy(data + eh.e_phoff + (size_t)ph_l3 * eh.e_phentsize, &l3, sizeof(l3));

                pdyn.p_offset = new_dyn_off;
                pdyn.p_vaddr = new_dyn_off;
                pdyn.p_paddr = new_dyn_off;
                pdyn.p_filesz = new_dyn_sz;
                pdyn.p_memsz = new_dyn_sz;
                memcpy(data + eh.e_phoff + (size_t)ph_dyn * eh.e_phentsize, &pdyn, sizeof(pdyn));

                if (ph_relro >= 0) {
                    Elf64_Phdr relro;
                    memcpy(&relro, data + eh.e_phoff + (size_t)ph_relro * eh.e_phentsize, sizeof(relro));
                    if (relro.p_offset == l3.p_offset) {
                        if (new_l3_fsz > relro.p_filesz) relro.p_filesz = new_l3_fsz;
                        if (needed_l3_msz > relro.p_memsz) relro.p_memsz = needed_l3_msz;
                        memcpy(data + eh.e_phoff + (size_t)ph_relro * eh.e_phentsize, &relro, sizeof(relro));
                    }
                }

                sh_dynamic.sh_addr = new_dyn_off;
                sh_dynamic.sh_offset = new_dyn_off;
                sh_dynamic.sh_size = new_dyn_sz;
                memcpy(data + eh.e_shoff + (size_t)idx_dynamic * eh.e_shentsize, &sh_dynamic, sizeof(sh_dynamic));

                mode_desc = "reloc_relro";
                final_dyn_off = new_dyn_off;
            } else {
                /* Path C: fallback into LOAD[1] RO zero gap right after shim_so string */
                size_t l1_dyn_off = (l1.p_filesz + 15u) & ~15u;
                size_t l1_dyn_end = l1_dyn_off + new_dyn_sz;
                if (l1_dyn_end > next_after_l1 || !range_is_zero(data, l1_dyn_off, new_dyn_sz, fsz)) {
                    fprintf(stderr, "ERROR: no zero gap in LOAD[3] (off=0x%zx sz=%zu) or LOAD[1] (off=0x%zx)\n",
                            new_dyn_off, new_dyn_sz, l1_dyn_off);
                    free(dyn_entries);
                    free(data);
                    return 1;
                }
                memcpy(data + l1_dyn_off, dyn_entries, new_dyn_sz);
                l1.p_filesz = l1_dyn_end;
                l1.p_memsz = l1_dyn_end;
                memcpy(data + eh.e_phoff + (size_t)ph_l1 * eh.e_phentsize, &l1, sizeof(l1));

                pdyn.p_offset = l1_dyn_off;
                pdyn.p_vaddr = l1_dyn_off;
                pdyn.p_paddr = l1_dyn_off;
                pdyn.p_filesz = new_dyn_sz;
                pdyn.p_memsz = new_dyn_sz;
                memcpy(data + eh.e_phoff + (size_t)ph_dyn * eh.e_phentsize, &pdyn, sizeof(pdyn));

                sh_dynamic.sh_addr = l1_dyn_off;
                sh_dynamic.sh_offset = l1_dyn_off;
                sh_dynamic.sh_size = new_dyn_sz;
                memcpy(data + eh.e_shoff + (size_t)idx_dynamic * eh.e_shentsize, &sh_dynamic, sizeof(sh_dynamic));

                mode_desc = "reloc_load1";
                final_dyn_off = l1_dyn_off;
            }
        }
    }

    if (check_only) {
        printf("CHECK_OK %s: sym[%d] %s -> %s mode=%s dyn=0x%zx strsz=0x%zx\n",
               in_path, sym_idx, old_sym, new_sym, mode_desc, final_dyn_off, final_strsz);
        free(dyn_entries);
        free(data);
        return 0;
    }

    FILE *out = fopen(out_path, "wb");
    if (!out) {
        fprintf(stderr, "ERROR: cannot write %s: %s\n", out_path, strerror(errno));
        free(dyn_entries);
        free(data);
        return 1;
    }
    if (fwrite(data, 1, fsz, out) != fsz || fclose(out) != 0) {
        fprintf(stderr, "ERROR: short write on %s\n", out_path);
        free(dyn_entries);
        free(data);
        return 1;
    }

    printf("PATCHED %s: sym[%d] %s -> %s DT_NEEDED=%s @ 0x%zx mode=%s dyn=0x%zx strsz=0x%zx\n",
           out_path, sym_idx, old_sym, new_sym, shim_so, shim_str_off, mode_desc, final_dyn_off, final_strsz);
    free(dyn_entries);
    free(data);
    return 0;
}
