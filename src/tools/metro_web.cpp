// metro_web: the web server. It connects the Api (src/web/api.cpp) to the cpp-httplib library.
//   metro_web [--db data/metro.db] [--web web] [--port 8080] [--bind 127.0.0.1]
//
// Everything that matters (routing, security checks, cookies, headers) is in Api and is tested without a network.
// This file only converts between the library's request/response types and ours, and sets timeouts and size limits.
// By default it listens on 127.0.0.1 only, so only this computer can reach it.
#include <cctype>
#include <cstdlib>
#include <iostream>
#include <map>
#include <string>
#include <vector>

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#endif
#include "httplib.h"

#include "../common/db.h"
#include "../web/api.h"
#include "../web/http.h"

namespace {

void usage() {
    std::cout << "Usage: metro_web [--db FILE] [--web FOLDER] [--port N] [--bind ADDRESS] [--secure-cookies] [--allow-origin URL]...\n"
                 "  --db FILE          database made by metro_db and metro_import (default data/metro.db)\n"
                 "  --web FOLDER       the web pages (default web)\n"
                 "  --port N           port to listen on (default 8080)\n"
                 "  --bind ADDR        address to listen on (default 127.0.0.1: this computer only)\n"
                 "  --secure-cookies   mark the session cookie Secure (only when users reach the site over HTTPS)\n"
                 "  --allow-origin URL also accept changes from pages at this origin, e.g. https://example.vercel.app\n"
                 "                     (exact match; may be given more than once)\n"
                 "metro_web itself has no HTTPS: do not expose it to a network you do not trust unless an HTTPS proxy is in front,\n"
                 "and never use real passwords on a shared network.\n";
}

// An origin as a browser sends it: "https://" or "http://", then a host (and optional :port), with no path, query or spaces.
bool validOrigin(const std::string& o) {
    std::string rest;
    if (o.rfind("https://", 0) == 0) rest = o.substr(8);
    else if (o.rfind("http://", 0) == 0) rest = o.substr(7);
    else return false;
    if (rest.empty() || rest.size() > 253) return false;
    for (unsigned char c : rest)
        if (!(std::isalnum(c) || c == '.' || c == '-' || c == ':')) return false;
    return true;
}

}  // namespace

int main(int argc, char** argv) {
    std::vector<std::string> args(argv + 1, argv + argc);
    std::string dbPath = "data/metro.db", webRoot = "web", bind = "127.0.0.1";
    int port = 8080;
    bool secureCookies = false;
    std::vector<std::string> allowedOrigins;
    for (size_t i = 0; i < args.size(); ++i) {
        const std::string& a = args[i];
        const bool hasValue = i + 1 < args.size();
        if (a == "--db" && hasValue) dbPath = args[++i];
        else if (a == "--secure-cookies") secureCookies = true;
        else if (a == "--allow-origin" && hasValue) {
            const std::string o = args[++i];
            if (!validOrigin(o)) {
                std::cerr << "--allow-origin needs an origin such as https://example.vercel.app (no path, no trailing slash)\n";
                return 2;
            }
            allowedOrigins.push_back(o);
        }
        else if (a == "--web" && hasValue) webRoot = args[++i];
        else if (a == "--bind" && hasValue) bind = args[++i];
        else if (a == "--port" && hasValue) {
            port = std::atoi(args[++i].c_str());
            if (port < 1 || port > 65535) {
                std::cerr << "--port must be between 1 and 65535\n";
                return 2;
            }
        } else if (a == "--help" || a == "-h") {
            usage();
            return 0;
        } else {
            std::cerr << "Unknown or incomplete option: " << a << "\n\n";
            usage();
            return 2;
        }
    }

    try {
        metro::Database db(dbPath, false);
        metro::web::ApiConfig cfg;
        cfg.webRoot = webRoot;
        cfg.secureCookies = secureCookies;
        cfg.allowedOrigins = allowedOrigins;
        cfg.log = [](const std::string& m) { std::cerr << "[error] " << m << "\n"; };
        metro::web::Api api(db, cfg);

        httplib::Server server;
        server.set_read_timeout(5, 0);
        server.set_write_timeout(5, 0);
        server.set_idle_interval(1, 0);
        server.set_payload_max_length(16 * 1024);

        auto handler = [&api](const httplib::Request& req, httplib::Response& res) {
            std::map<std::string, std::string> headers;
            for (const auto& h : req.headers) headers[h.first] = h.second;
            metro::web::Request converted = metro::web::makeRequest(req.method, req.target, headers, req.body);
            converted.remoteAddr = req.remote_addr;   // the admin tools only answer requests from this computer
            const metro::web::Response out = api.handle(converted);
            res.status = out.status;
            for (const auto& h : out.headers) res.set_header(h.first, h.second);
            res.set_content(out.body, out.contentType);
        };
        server.Get(".*", handler);
        server.Post(".*", handler);
        server.Delete(".*", handler);
        server.Put(".*", handler);
        server.Patch(".*", handler);
        server.Options(".*", handler);

        std::cout << "MetroGo is running at http://" << (bind == "0.0.0.0" ? std::string("localhost") : bind) << ":" << port << "/\n"
                  << "Data version " << api.dataVersion() << ". Press Ctrl+C to stop.\n";
        if (secureCookies) std::cout << "Session cookies are marked Secure.\n";
        for (const auto& o : allowedOrigins) std::cout << "Also accepting changes from pages at " << o << "\n";
        std::cout << std::flush;   // show these lines at once, also when output goes to a log rather than a terminal
        if (!server.listen(bind.c_str(), port)) {
            std::cerr << "Could not listen on " << bind << ":" << port << ". Is another program using that port?\n";
            return 1;
        }
    } catch (const std::exception& e) {
        std::cerr << "ERROR: " << e.what() << "\n";
        return 1;
    }
    return 0;
}
