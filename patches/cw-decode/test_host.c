/* Check the production assembly's Morse tree against independent codewords. */
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void) {
    static const char *const letters[] = {
        ".-", "-...", "-.-.", "-..", ".", "..-.", "--.", "....", "..",
        ".---", "-.-", ".-..", "--", "-.", "---", ".--.", "--.-", ".-.",
        "...", "-", "..-", "...-", ".--", "-..-", "-.--", "--..",
    };
    static const char *const digits[] = {
        "-----", ".----", "..---", "...--", "....-", ".....", "-....", "--...",
        "---..", "----.",
    };
    static const struct { char character; const char *code; } punctuation[] = {
        {'/', "-..-."}, {'.', ".-.-.-"}, {',', "--..--"}, {'-', "-....-"},
        {'@', ".--.-."}, {':', "---..."}, {'=', "-...-"},
    };
    char tree[128], line[128], row[128];
    FILE *assembly = fopen("patches/cw-decode/entry.s", "r");
    assert(assembly != NULL);
    do {
        assert(fgets(line, sizeof(line), assembly) != NULL);
    } while (strcmp(line, "morse:\n") != 0);
    size_t length = 0;
    while (fgets(line, sizeof(line), assembly) && sscanf(line, " .ascii \"%127[^\"]\"", row) == 1) {
        size_t n = strlen(row);
        assert(length + n <= sizeof(tree));
        memcpy(tree + length, row, n);
        length += n;
    }
    assert(fclose(assembly) == 0);
    assert(length == sizeof(tree));
    assert(tree[0] == '?' && tree[1] == '?');

    for (size_t i = 0; i < 26 + 10 + sizeof(punctuation) / sizeof(punctuation[0]); ++i) {
        const char *code;
        char character;
        if (i < 26) {
            code = letters[i];
            character = (char)('A' + i);
        } else if (i < 36) {
            code = digits[i - 26];
            character = (char)('0' + i - 26);
        } else {
            code = punctuation[i - 36].code;
            character = punctuation[i - 36].character;
        }
        unsigned node = 1;
        for (; *code; ++code) node = 2 * node + (*code == '-');
        assert(node < sizeof(tree));
        assert(tree[node] == character);
    }
    return 0;
}
