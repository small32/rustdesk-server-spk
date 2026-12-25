package main

import (
	"crypto/rand"
	"crypto/subtle"
	"embed"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

//go:embed index.html style.css app.js
var assets embed.FS

const webUIPort = 21120

var (
	domainRe = regexp.MustCompile(`^[A-Za-z0-9._:-]+$`)
	keyRe    = regexp.MustCompile(`^[A-Za-z0-9+/=_-]+$`)
	sessions = struct {
		sync.Mutex
		items map[string]time.Time
	}{items: map[string]time.Time{}}
)

func varDir() string {
	if v := os.Getenv("PKG_VAR"); v != "" {
		return v
	}
	return "/var/packages/rustdesk-server/var"
}

func configPath() string  { return filepath.Join(varDir(), "rustdesk-server.conf") }
func tokenPath() string   { return filepath.Join(varDir(), "webui.token") }
func publicKeyPath() string { return filepath.Join(varDir(), "id_ed25519.pub") }

func randomHex(n int) (string, error) {
	b := make([]byte, n)
	if _, err := rand.Read(b); err != nil {
		return "", err
	}
	return hex.EncodeToString(b), nil
}

func readConfig() (map[string]string, error) {
	result := map[string]string{}
	data, err := os.ReadFile(configPath())
	if errors.Is(err, os.ErrNotExist) {
		return result, nil
	}
	if err != nil {
		return nil, err
	}
	for _, line := range strings.Split(string(data), "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		if ok {
			result[strings.TrimSpace(key)] = strings.TrimSpace(value)
		}
	}
	return result, nil
}

func writeConfig(m map[string]string) error {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	var b strings.Builder
	b.WriteString("# RustDesk Server configuration (key=value, no quotes)\n")
	for _, k := range keys {
		b.WriteString(k)
		b.WriteString("=")
		b.WriteString(m[k])
		b.WriteString("\n")
	}
	tmp, err := os.CreateTemp(varDir(), ".rustdesk-conf-*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if err := tmp.Chmod(0640); err != nil {
		tmp.Close()
		return err
	}
	if _, err := tmp.WriteString(b.String()); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Sync(); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), configPath())
}

func getToken() (string, error) {
	data, err := os.ReadFile(tokenPath())
	if err == nil {
		if token := strings.TrimSpace(string(data)); token != "" {
			return token, nil
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	token, err := randomHex(24)
	if err != nil {
		return "", err
	}
	if err := os.WriteFile(tokenPath(), []byte(token+"\n"), 0600); err != nil {
		return "", err
	}
	return token, nil
}

func newSession() (string, error) {
	sid, err := randomHex(24)
	if err != nil {
		return "", err
	}
	sessions.Lock()
	defer sessions.Unlock()
	now := time.Now()
	for k, exp := range sessions.items {
		if now.After(exp) {
			delete(sessions.items, k)
		}
	}
	sessions.items[sid] = now.Add(24 * time.Hour)
	return sid, nil
}

func authenticated(r *http.Request) bool {
	cookie, err := r.Cookie("sid")
	if err != nil || cookie.Value == "" {
		return false
	}
	sessions.Lock()
	defer sessions.Unlock()
	exp, ok := sessions.items[cookie.Value]
	if !ok || time.Now().After(exp) {
		delete(sessions.items, cookie.Value)
		return false
	}
	return true
}

func validPost(r *http.Request) bool {
	if !strings.HasPrefix(r.Header.Get("Content-Type"), "application/json") {
		return false
	}
	if origin := r.Header.Get("Origin"); origin != "" {
		u, err := url.Parse(origin)
		if err != nil || !strings.EqualFold(u.Host, r.Host) {
			return false
		}
	}
	return true
}

func writeJSON(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

func handleLogin(w http.ResponseWriter, r *http.Request) {
	if !validPost(r) {
		writeJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "请求格式无效"})
		return
	}
	var body struct {
		Password string `json:"password"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&body); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "请求格式无效"})
		return
	}
	token, err := getToken()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]any{"ok": false, "error": "无法读取管理密码"})
		return
	}
	if subtle.ConstantTimeCompare([]byte(body.Password), []byte(token)) != 1 {
		writeJSON(w, http.StatusUnauthorized, map[string]any{"ok": false, "error": "密码错误"})
		return
	}
	sid, err := newSession()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]any{"ok": false, "error": "无法创建会话"})
		return
	}
	http.SetCookie(w, &http.Cookie{
		Name:     "sid",
		Value:    sid,
		Path:     "/",
		HttpOnly: true,
		SameSite: http.SameSiteStrictMode,
		MaxAge:   86400,
	})
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func handleLogout(w http.ResponseWriter, r *http.Request) {
	if !validPost(r) {
		writeJSON(w, http.StatusBadRequest, map[string]any{"ok": false})
		return
	}
	if cookie, err := r.Cookie("sid"); err == nil {
		sessions.Lock()
		delete(sessions.items, cookie.Value)
		sessions.Unlock()
	}
	http.SetCookie(w, &http.Cookie{Name: "sid", Value: "", Path: "/", MaxAge: -1, HttpOnly: true})
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

type configView struct {
	Domain    string `json:"domain"`
	HBBSPort  int    `json:"hbbs_port"`
	HBBRPort  int    `json:"hbbr_port"`
	UseKey    bool   `json:"use_key"`
	Key       string `json:"key"`
	PublicKey string `json:"public_key"`
}

func intOr(m map[string]string, key string, fallback int) int {
	v, err := strconv.Atoi(m[key])
	if err != nil {
		return fallback
	}
	return v
}

func handleConfig(w http.ResponseWriter, r *http.Request) {
	if !authenticated(r) {
		writeJSON(w, http.StatusOK, map[string]any{"authenticated": false})
		return
	}
	m, err := readConfig()
	if err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]any{"error": "读取配置失败"})
		return
	}
	if r.Method == http.MethodGet {
		domain := m["DOMAIN"]
		if domain == "" && m["RELAY_SERVERS"] != "" {
			domain, _, _ = strings.Cut(m["RELAY_SERVERS"], ",")
			domain, _, _ = strings.Cut(domain, ":")
		}
		pub, _ := os.ReadFile(publicKeyPath())
		view := configView{
			Domain:    domain,
			HBBSPort:  intOr(m, "HBBS_PORT", 21116),
			HBBRPort:  intOr(m, "HBBR_PORT", 21117),
			UseKey:    m["ENCRYPTED_ONLY"] == "1" || m["KEY"] != "",
			Key:       m["KEY"],
			PublicKey: strings.TrimSpace(string(pub)),
		}
		writeJSON(w, http.StatusOK, map[string]any{"authenticated": true, "config": view})
		return
	}
	if r.Method != http.MethodPost || !validPost(r) {
		writeJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "请求格式无效"})
		return
	}
	var req configView
	if err := json.NewDecoder(io.LimitReader(r.Body, 8192)).Decode(&req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": "请求格式无效"})
		return
	}
	if err := validateConfig(req); err != nil {
		writeJSON(w, http.StatusBadRequest, map[string]any{"ok": false, "error": err.Error()})
		return
	}
	m["DOMAIN"] = req.Domain
	delete(m, "RELAY_SERVERS")
	m["HBBS_PORT"] = strconv.Itoa(req.HBBSPort)
	m["HBBR_PORT"] = strconv.Itoa(req.HBBRPort)
	if req.UseKey {
		m["ENCRYPTED_ONLY"] = "1"
	} else {
		m["ENCRYPTED_ONLY"] = "0"
	}
	m["KEY"] = req.Key
	if err := writeConfig(m); err != nil {
		writeJSON(w, http.StatusInternalServerError, map[string]any{"ok": false, "error": "写入配置失败"})
		return
	}
	reloadSupervisor()
	writeJSON(w, http.StatusOK, map[string]any{"ok": true})
}

func validateConfig(c configView) error {
	if c.Domain != "" && (!domainRe.MatchString(c.Domain) || len(c.Domain) > 253) {
		return errors.New("域名或IP地址包含无效字符")
	}
	if c.Key != "" && (!keyRe.MatchString(c.Key) || len(c.Key) > 256) {
		return errors.New("KEY 包含无效字符")
	}
	if c.HBBSPort < 3 || c.HBBSPort > 65533 || c.HBBRPort < 1 || c.HBBRPort > 65533 {
		return errors.New("端口超出有效范围")
	}
	ports := []struct {
		port int
		name string
	}{
		{c.HBBSPort - 1, "hbbs NAT类型测试端口"},
		{c.HBBSPort, "hbbs ID注册端口"},
		{c.HBBSPort + 2, "hbbs WEB客户端端口"},
		{c.HBBRPort, "hbbr 中继服务端口"},
		{c.HBBRPort + 2, "hbbr WEB客户端端口"},
		{webUIPort, "管理界面端口"},
	}
	seen := map[int]string{}
	for _, p := range ports {
		if prev, ok := seen[p.port]; ok {
			return errors.New(p.name + " 与 " + prev + " 冲突")
		}
		seen[p.port] = p.name
	}
	return nil
}

func reloadSupervisor() {
	data, err := os.ReadFile(filepath.Join(varDir(), "run", "rustdesk-server.pid"))
	if err != nil {
		return
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(data)))
	if err != nil || pid <= 1 || pid != os.Getppid() {
		return
	}
	_ = syscall.Kill(pid, syscall.SIGHUP)
}

func main() {
	if _, err := getToken(); err != nil {
		panic(err)
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/api/login", handleLogin)
	mux.HandleFunc("/api/logout", handleLogout)
	mux.HandleFunc("/api/config", handleConfig)
	mux.Handle("/", http.FileServer(http.FS(assets)))

	addr := os.Getenv("WEBUI_ADDR")
	if addr == "" {
		addr = ":" + strconv.Itoa(webUIPort)
	}
	server := &http.Server{Addr: addr, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	if err := server.ListenAndServe(); err != nil {
		panic(err)
	}
}
