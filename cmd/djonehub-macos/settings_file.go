package main

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// settingsFile is a small JSON settings file in Application Support/DJOneHub
// shared by every module worker: it rereads the file when another process
// changed it and writes under a file lock so no update is lost.
type settingsFile[T any] struct {
	name       string
	mu         sync.Mutex
	path       string
	loadedPath string
	modTime    time.Time
	value      T
	raw        []byte
}

// writeFileAtomic writes data to a temporary file in the same directory with
// perm (typically 0600) and atomically renames it over path.
func writeFileAtomic(path string, data []byte, perm os.FileMode) error {
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	f, err := os.CreateTemp(dir, "."+filepath.Base(path)+".tmp-*")
	if err != nil {
		return err
	}
	tmpName := f.Name()
	renamed := false
	defer func() {
		if !renamed {
			_ = os.Remove(tmpName)
		}
	}()
	if err := f.Chmod(perm); err != nil {
		_ = f.Close()
		return err
	}
	if _, err := f.Write(data); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		return err
	}
	renamed = true
	return nil
}

func (f *settingsFile[T]) pathLocked() string {
	if f.path == "" {
		if dir, err := os.UserConfigDir(); err == nil {
			f.path = filepath.Join(dir, "DJOneHub", f.name)
		}
	}
	return f.path
}

func (f *settingsFile[T]) reloadLocked() {
	path := f.pathLocked()
	if path == "" {
		return
	}
	if path != f.loadedPath {
		var zero T
		f.value, f.raw, f.modTime, f.loadedPath = zero, nil, time.Time{}, path
	}
	info, err := os.Stat(path)
	if err != nil {
		if os.IsNotExist(err) {
			var zero T
			f.value, f.raw, f.modTime = zero, nil, time.Time{}
		}
		return
	}
	if f.raw != nil && info.ModTime().Equal(f.modTime) {
		return
	}
	var next T
	if b, err := os.ReadFile(path); err == nil && json.Unmarshal(b, &next) == nil {
		f.value, f.raw, f.modTime = next, b, info.ModTime()
	}
}

// cloneLocked returns a deep copy of f.value via cached JSON bytes so callers
// never alias live map or slice references owned by settingsFile.
func (f *settingsFile[T]) cloneLocked() T {
	raw := f.raw
	if raw == nil {
		b, err := json.Marshal(f.value)
		if err != nil {
			var zero T
			return zero
		}
		raw = b
	}
	var out T
	if err := json.Unmarshal(raw, &out); err != nil {
		var zero T
		return zero
	}
	return out
}

// read runs fn while holding f.mu so hot read paths inspect f.value without
// allocating a deep copy. fn must not retain map/slice references from v or
// call back into f.
func (f *settingsFile[T]) read(fn func(T)) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.reloadLocked()
	fn(f.value)
}

func (f *settingsFile[T]) get() T {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.reloadLocked()
	return f.cloneLocked()
}

func (f *settingsFile[T]) update(change func(*T)) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	path := f.pathLocked()
	if path == "" {
		return errors.New("无法确定设置保存位置")
	}
	return withSharedFileLock(path, func() error {
		f.reloadLocked()
		next := f.cloneLocked()
		change(&next)
		b, err := json.MarshalIndent(next, "", "  ")
		if err != nil {
			return err
		}
		if err := writeFileAtomic(path, b, 0600); err != nil {
			return err
		}
		f.value = next
		f.raw = b
		f.loadedPath = path
		if info, err := os.Stat(path); err == nil {
			f.modTime = info.ModTime()
		}
		return nil
	})
}
