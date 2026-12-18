package main

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
	"time"
)

type config struct {
	Args, Env        []string
	Dir, User, Token string
}

type identity struct {
	uid, gid   uint32
	name, home string
}

func number(s string) (uint32, bool) {
	n, err := strconv.ParseUint(s, 10, 32)
	return uint32(n), err == nil && n != 4294967295
}

func records(path string) [][]string {
	b, _ := os.ReadFile(path)
	out := [][]string{}
	for _, line := range strings.Split(string(b), "\n") {
		out = append(out, strings.Split(line, ":"))
	}
	return out
}

func credentials(spec string) (identity, error) {
	if spec == "" {
		spec = "0"
	}
	user, group, explicit := strings.Cut(spec, ":")
	uid, numeric := number(user)
	id := identity{uid: uid, home: "/"}
	for _, r := range records("/etc/passwd") {
		if len(r) < 7 {
			continue
		}
		u, uok := number(r[2])
		g, gok := number(r[3])
		if uok && gok && ((numeric && u == uid) || (!numeric && r[0] == user)) {
			id = identity{u, g, r[0], r[5]}
			break
		}
	}
	if !numeric && id.name == "" {
		return id, fmt.Errorf("unknown image user %q", user)
	}
	if explicit {
		if g, ok := number(group); ok {
			id.gid = g
			return id, nil
		}
		for _, r := range records("/etc/group") {
			if len(r) >= 3 && r[0] == group {
				if g, ok := number(r[2]); ok {
					id.gid = g
					return id, nil
				}
			}
		}
		return id, fmt.Errorf("unknown image group %q", group)
	}
	return id, nil
}

func mount(source, target, fs string, flags uintptr) error {
	if err := os.MkdirAll(target, 0755); err != nil {
		return err
	}
	return syscall.Mount(source, target, fs, flags, "")
}

func inGuest(c config) (int, error) {
	if err := mount("devtmpfs", "/dev", "devtmpfs", 0); err != nil {
		return 125, err
	}
	var err error
	for i := 0; i < 50; i++ {
		err = mount("/dev/vda", "/rootfs", "ext4", 0)
		if err == nil {
			break
		}
		time.Sleep(100 * time.Millisecond)
	}
	if err != nil {
		return 125, fmt.Errorf("mount root disk: %w", err)
	}
	if err = syscall.Chroot("/rootfs"); err != nil {
		return 125, err
	}
	if err = os.Chdir("/"); err != nil {
		return 125, err
	}
	for _, m := range [][2]string{{"/dev", "devtmpfs"}, {"/proc", "proc"}, {"/sys", "sysfs"}, {"/dev/shm", "tmpfs"}} {
		if err = mount(m[1], m[0], m[1], 0); err != nil {
			return 125, fmt.Errorf("mount %s: %w", m[0], err)
		}
	}
	// Make Firecracker SendCtrlAltDel notify PID 1 instead of hard-rebooting.
	if err = os.WriteFile("/proc/sys/kernel/ctrl-alt-del", []byte("0\n"), 0); err != nil {
		return 125, fmt.Errorf("enable graceful shutdown: %w", err)
	}
	for _, link := range [][2]string{{"/proc/self/fd", "/dev/fd"}, {"/proc/self/fd/0", "/dev/stdin"}, {"/proc/self/fd/1", "/dev/stdout"}, {"/proc/self/fd/2", "/dev/stderr"}} {
		if err = os.Symlink(link[0], link[1]); err != nil && !os.IsExist(err) {
			return 125, err
		}
	}
	id, err := credentials(c.User)
	if err != nil {
		return 126, err
	}
	if err = os.MkdirAll(c.Dir, 0755); err != nil {
		return 126, err
	}
	if err = os.Chdir(c.Dir); err != nil {
		return 126, err
	}
	env := map[string]string{"PATH": "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin", "HOME": id.home}
	for _, v := range c.Env {
		k, value, ok := strings.Cut(v, "=")
		if ok && k != "" {
			env[k] = value
		}
	}
	path := c.Args[0]
	if !strings.ContainsRune(path, '/') {
		for _, dir := range filepath.SplitList(env["PATH"]) {
			if dir == "" {
				dir = "."
			}
			p := filepath.Join(dir, path)
			info, e := os.Stat(p)
			if e == nil && info.Mode().IsRegular() && info.Mode().Perm()&0111 != 0 {
				path, err = filepath.Abs(p)
				if err != nil {
					return 126, err
				}
				break
			}
		}
		if path == c.Args[0] {
			return 127, fmt.Errorf("command %q not found in guest PATH", path)
		}
	}
	cmd := &exec.Cmd{Path: path, Args: c.Args, Stdin: nil, Stdout: os.Stdout, Stderr: os.Stderr}
	for k, v := range env {
		cmd.Env = append(cmd.Env, k+"="+v)
	}
	groups := []uint32{}
	if id.name != "" && !strings.Contains(c.User, ":") {
		for _, r := range records("/etc/group") {
			if len(r) >= 4 {
				for _, name := range strings.Split(r[3], ",") {
					if name == id.name {
						if g, ok := number(r[2]); ok {
							groups = append(groups, g)
						}
					}
				}
			}
		}
	}
	cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true, Credential: &syscall.Credential{Uid: id.uid, Gid: id.gid, Groups: groups}}
	sigs := make(chan os.Signal, 8)
	signal.Notify(sigs, syscall.SIGINT, syscall.SIGTERM, syscall.SIGCHLD)
	defer signal.Stop(sigs)
	if err := cmd.Start(); err != nil {
		return 126, err
	}
	pid := cmd.Process.Pid
	defer cmd.Process.Release()
	for {
		var status syscall.WaitStatus
		got, err := syscall.Wait4(-1, &status, syscall.WNOHANG, nil)
		if err == syscall.EINTR {
			continue
		}
		if err != nil {
			return 125, err
		}
		if got == pid {
			if status.Signaled() {
				return 128 + int(status.Signal()), nil
			}
			return status.ExitStatus(), nil
		}
		if got > 0 {
			continue
		}
		switch <-sigs {
		case syscall.SIGTERM, syscall.SIGINT:
			_ = syscall.Kill(-pid, syscall.SIGTERM)
		}
	}
}

func main() {
	if os.Getpid() != 1 {
		fmt.Fprintln(os.Stderr, "fc-init must run as guest PID 1")
		os.Exit(125)
	}
	var c config
	b, err := os.ReadFile("/fc-launch.json")
	if err == nil {
		err = json.Unmarshal(b, &c)
	}
	code := 125
	if err == nil && len(c.Args) > 0 {
		code, err = inGuest(c)
	} else if err == nil {
		err = fmt.Errorf("empty guest command")
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "fc-init:", err)
	}
	_ = syscall.Kill(-1, syscall.SIGTERM)
	time.Sleep(200 * time.Millisecond)
	_ = syscall.Kill(-1, syscall.SIGKILL)
	syscall.Sync()
	fmt.Printf("\nFC-RESULT %s %d\n", c.Token, code)
	_ = syscall.Reboot(syscall.LINUX_REBOOT_CMD_RESTART)
	for {
		time.Sleep(time.Hour)
	}
}
