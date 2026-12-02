#include "../includes/beacon.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <unistd.h>
#include <dirent.h>
#include <sys/stat.h>

#ifdef TARGET_MACOS

static int mkdirs(const char *path) {
    char buf[1024];
    int len = (int)strlen(path);
    if (len == 0) return 0;
    snprintf(buf, sizeof(buf), "%s", path);
    for (char *p = buf + 1; *p; p++) {
        if (*p == '/') {
            *p = '\0';
            mkdir(buf, 0755);
            *p = '/';
        }
    }
    int rc = mkdir(buf, 0755);
    if (rc == 0) return 0;
    struct stat st;
    if (stat(buf, &st) == 0 && S_ISDIR(st.st_mode)) return 0;
    return -1;
}

static const char *plist_path(const char *label, char *out, size_t out_size) {
    const char *home = getenv("HOME");
    if (!home) home = "/";
    snprintf(out, out_size, "%s/Library/LaunchAgents/%s.plist", home, label);
    return out;
}

void coffee(int argc, char **argv) {
    if (argc < 1) {
        BeaconPrintf("Usage: launchagent <list|add|remove> [label] [program]");
        return;
    }

    char *action = argv[0];
    bof_result_t *result = bof_result_create(16384);
    if (!result) { BeaconPrintf("Error: malloc"); return; }

    if (strcmp(action, "list") == 0) {
        const char *home = getenv("HOME");
        if (!home) home = "/";
        char dirpath[1024];
        snprintf(dirpath, sizeof(dirpath), "%s/Library/LaunchAgents", home);

        bof_result_append(result, "{\"success\":true,\"agents\":[");
        DIR *dir = opendir(dirpath);
        int first = 1;
        if (dir) {
            struct dirent *entry;
            while ((entry = readdir(dir)) != NULL) {
                size_t len = strlen(entry->d_name);
                if (len < 6) continue;
                if (strcmp(entry->d_name + len - 5, ".plist") != 0) continue;
                if (entry->d_name[0] == '.') continue;
                if (!first) bof_result_append(result, ",");
                first = 0;
                bof_result_append(result, "{\"label\":\"");
                bof_result_append(result, entry->d_name);
                bof_result_append(result, "\"}");
            }
            closedir(dir);
        }
        bof_result_append(result, "]}");
        bof_result_send(result);
        bof_result_destroy(result);
        return;
    }

    if (strcmp(action, "add") == 0) {
        if (argc < 3) {
            bof_result_append(result, "{\"success\":false,\"error\":\"usage: add <label> <program_path>\"}");
            bof_result_send(result);
            bof_result_destroy(result);
            return;
        }
        char *label = argv[1];
        char *program = argv[2];

        const char *home = getenv("HOME");
        if (!home) home = "/";
        char dirpath[1024];
        snprintf(dirpath, sizeof(dirpath), "%s/Library/LaunchAgents", home);
        char plist[1280];
        snprintf(plist, sizeof(plist), "%s/%s.plist", dirpath, label);

        int ok = 1;
        if (mkdirs(dirpath) != 0) ok = 0;

        FILE *f = fopen(plist, "w");
        if (f) {
            fprintf(f, "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n");
            fprintf(f, "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n");
            fprintf(f, "<plist version=\"1.0\">\n");
            fprintf(f, "<dict>\n");
            fprintf(f, "  <key>Label</key>\n");
            fprintf(f, "  <string>%s</string>\n", label);
            fprintf(f, "  <key>ProgramArguments</key>\n");
            fprintf(f, "  <array>\n");
            fprintf(f, "    <string>%s</string>\n", program);
            fprintf(f, "  </array>\n");
            fprintf(f, "  <key>RunAtLoad</key>\n");
            fprintf(f, "  <true/>\n");
            fprintf(f, "</dict>\n");
            fprintf(f, "</plist>\n");
            fclose(f);
        } else {
            ok = 0;
        }

        bof_result_append(result, "{\"success\":");
        bof_result_append(result, ok ? "true" : "false");
        bof_result_append(result, ",");
        bof_field_str(result, "label", label);
        bof_field_str(result, "plist", plist);
        bof_field_str(result, "program", program);
        bof_result_trim(result);
        bof_result_append(result, "}");
        bof_result_send(result);
        bof_result_destroy(result);
        return;
    }

    if (strcmp(action, "remove") == 0) {
        if (argc < 2) {
            bof_result_append(result, "{\"success\":false,\"error\":\"usage: remove <label>\"}");
            bof_result_send(result);
            bof_result_destroy(result);
            return;
        }
        char plist[1280];
        plist_path(argv[1], plist, sizeof(plist));
        int rc = unlink(plist);
        bof_result_append(result, "{\"success\":");
        bof_result_append(result, rc == 0 ? "true" : "false");
        bof_result_append(result, ",");
        bof_field_str(result, "label", argv[1]);
        bof_field_str(result, "plist", plist);
        bof_result_trim(result);
        bof_result_append(result, "}");
        bof_result_send(result);
        bof_result_destroy(result);
        return;
    }

    bof_result_append(result, "{\"success\":false,\"error\":\"unknown action: ");
    bof_result_append(result, action);
    bof_result_append(result, "\"}");
    bof_result_send(result);
    bof_result_destroy(result);
}

#else

void coffee(int argc, char **argv) {
    bof_result_t *result = bof_result_create(256);
    if (!result) { BeaconPrintf("Error: malloc"); return; }
    bof_result_append(result, "{\"success\":false,\"message\":\"macOS only\"}");
    bof_result_send(result);
    bof_result_destroy(result);
}

#endif
