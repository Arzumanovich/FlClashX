//go:build ios

package core

import (
	"fmt"
	"os"
	"runtime/debug"
	"sync"
	"time"

	"github.com/metacubex/mihomo/common/observable"
	"github.com/metacubex/mihomo/log"
	"golang.org/x/sys/unix"
)

// The iOS test builds keep a log of their own in the App Group, which the
// app hands over through the share sheet: every core log line at every level,
// and what the Go runtime prints when it dies (a panic or a fatal error ends
// the process with no crash report, and the system never shows stderr).

const fileLogLimit = 3 << 20

var fileLog struct {
	sync.Mutex
	path         string
	file         *os.File
	size         int64
	subscription observable.Subscription[log.Event]
}

// StartFileLog writes the core's log to path (path.1 keeps the previous
// part) and the runtime's last words to path.crash and path.stderr.
func StartFileLog(path string) bool {
	fileLog.Lock()
	defer fileLog.Unlock()
	if fileLog.subscription != nil {
		return true
	}
	if !openFileLogLocked(path) {
		return false
	}
	if crash, err := os.OpenFile(path+".crash", os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644); err == nil {
		_, _ = fmt.Fprintf(crash, "--- process %d started %s\n", os.Getpid(), time.Now().Format(time.RFC3339))
		_ = debug.SetCrashOutput(crash, debug.CrashOptions{})
		_ = crash.Close()
	}
	if stderr, err := os.OpenFile(path+".stderr", os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644); err == nil {
		if info, err := stderr.Stat(); err == nil && info.Size() > fileLogLimit {
			_ = stderr.Truncate(0)
		}
		_, _ = fmt.Fprintf(stderr, "--- process %d started %s\n", os.Getpid(), time.Now().Format(time.RFC3339))
		_ = unix.Dup2(int(stderr.Fd()), 2)
		_ = stderr.Close()
	}
	fileLog.subscription = log.Subscribe()
	go pumpFileLog(fileLog.subscription)
	writeFileLogLocked("INFO", fmt.Sprintf("[FILELOG] started, pid %d, core %s", os.Getpid(), handleGetCoreVersion()))
	return true
}

// StopFileLog stops the core log; the crash output stays set, since a crash
// is what the log is for.
func StopFileLog() {
	fileLog.Lock()
	defer fileLog.Unlock()
	if fileLog.subscription == nil {
		return
	}
	log.UnSubscribe(fileLog.subscription)
	fileLog.subscription = nil
	writeFileLogLocked("INFO", "[FILELOG] stopped")
	if fileLog.file != nil {
		_ = fileLog.file.Close()
		fileLog.file = nil
	}
}

func openFileLogLocked(path string) bool {
	file, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o644)
	if err != nil {
		return false
	}
	info, err := file.Stat()
	if err != nil {
		_ = file.Close()
		return false
	}
	fileLog.path = path
	fileLog.file = file
	fileLog.size = info.Size()
	return true
}

func pumpFileLog(subscription observable.Subscription[log.Event]) {
	for event := range subscription {
		fileLog.Lock()
		if fileLog.subscription == subscription {
			writeFileLogLocked(event.Type(), event.Payload)
		}
		fileLog.Unlock()
	}
}

func writeFileLogLocked(level, payload string) {
	if fileLog.file == nil {
		return
	}
	if fileLog.size > fileLogLimit {
		_ = fileLog.file.Close()
		_ = os.Rename(fileLog.path, fileLog.path+".1")
		if !openFileLogLocked(fileLog.path) {
			fileLog.file = nil
			return
		}
	}
	line := fmt.Sprintf("%s %s %s\n", time.Now().Format("2006-01-02T15:04:05.000"), level, payload)
	written, _ := fileLog.file.WriteString(line)
	fileLog.size += int64(written)
}
