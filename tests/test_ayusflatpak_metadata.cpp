// SPDX-License-Identifier: GPL-3.0-or-later
#include "ayusflatpak_metadata.hpp"
#include <iostream>
#include <cstdlib>
#include <cstring>

using namespace ayusos::flatpak;
#define CHECK(expression) do { if (!(expression)) { std::cerr << __LINE__ << ": " #expression "\n"; std::exit(1); } } while (false)

static std::optional<Metadata> parse(const char* text) {
    std::unique_ptr<GKeyFile,decltype(&g_key_file_unref)> key(g_key_file_new(),&g_key_file_unref);
    if (!g_key_file_load_from_data(key.get(),text,std::strlen(text),G_KEY_FILE_NONE,nullptr)) return std::nullopt;
    return fingerprints(key.get());
}
int main() {
    const auto a=parse("[Application]\nname=org.example.App\ncommand=myapp\n[Context]\nfilesystems=home;\nsockets=wayland;\n");
    const auto same=parse("[Context]\nsockets=wayland;\nfilesystems=home;\n[Application]\ncommand=myapp\nname=org.example.App\n");
    CHECK(a && same && a->complete==same->complete && a->permissions==same->permissions);
    const auto harmless=parse("[Application]\nname=org.example.App\ncommand=newapp\n[Context]\nfilesystems=home;\nsockets=wayland;\n");
    CHECK(harmless && a->complete!=harmless->complete && a->permissions==harmless->permissions);
    const auto expanded=parse("[Application]\nname=org.example.App\ncommand=myapp\n[Context]\nfilesystems=host;\nsockets=wayland;\n");
    CHECK(expanded && a->permissions!=expanded->permissions);
    const auto bus=parse("[Application]\nname=org.example.App\ncommand=myapp\n[Context]\nfilesystems=home;\nsockets=wayland;\n[Session Bus Policy]\norg.example.Service=talk\n");
    CHECK(bus && a->permissions!=bus->permissions);
    const auto unknown=parse("[Application]\nname=org.example.App\ncommand=myapp\n[Context]\nfilesystems=home;\nsockets=wayland;\n[Future Permission]\naccess=all\n");
    CHECK(unknown && a->permissions!=unknown->permissions);
    CHECK(!fingerprints(nullptr));
    CHECK(!parse("invalid-file"));
    std::cout << "AYUSOS_FLATPAK_PERMISSION_DIFF_PASS\n";
}
