package main

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/iniwex5/vohive/internal/esim"
)

// Reading a whole eSIM card over AT+CSIM takes from several seconds to a
// minute, and the module worker (with its in-memory cache) restarts after
// every module reboot or Profile switch. The last overview is kept on disk so
// the page shows it at once while the card is read again in the background.

var (
	savedOverviewMu         sync.Mutex
	savedOverviewLast       []byte
	savedOverviewRefreshMu  sync.Mutex
	savedOverviewRefreshing bool
)

func esimOverviewCachePath() string { return moduleStatePath("esim-overview.json") }

func loadSavedESIMOverview() *esim.EsimOverview {
	path := esimOverviewCachePath()
	if path == "" {
		return nil
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var overview esim.EsimOverview
	if json.Unmarshal(data, &overview) != nil || len(overview.Profiles) == 0 && overview.ChipInfo == nil {
		return nil
	}
	return &overview
}

func saveESIMOverview(overview *esim.EsimOverview) {
	path := esimOverviewCachePath()
	data, err := json.Marshal(overview)
	if path == "" || err != nil {
		return
	}
	savedOverviewMu.Lock()
	defer savedOverviewMu.Unlock()
	if bytes.Equal(data, savedOverviewLast) {
		return
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return
	}
	if writeFileAtomicPrivate(path, data) == nil {
		savedOverviewLast = data
	}
}

func writeFileAtomicPrivate(path string, data []byte) error {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, ".tmp-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	ok := false
	defer func() {
		if !ok {
			_ = tmp.Close()
			_ = os.Remove(tmpName)
		}
	}()
	if err := tmp.Chmod(0o600); err != nil {
		return err
	}
	if _, err := tmp.Write(data); err != nil {
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		return err
	}
	ok = true
	return nil
}

func forgetSavedESIMOverview() {
	savedOverviewMu.Lock()
	defer savedOverviewMu.Unlock()
	savedOverviewLast = nil
	if path := esimOverviewCachePath(); path != "" {
		_ = os.Remove(path)
	}
}

// refreshSavedESIMOverview reads the card and keeps the result on disk; only a
// confirmed physical SIM drops the saved copy (transient busy/timeout errors
// keep the last known overview intact). Coalesced so concurrent callers never
// pile up background goroutines.
func refreshSavedESIMOverview(manager *esim.Manager) {
	if manager == nil {
		return
	}
	savedOverviewRefreshMu.Lock()
	if savedOverviewRefreshing {
		savedOverviewRefreshMu.Unlock()
		return
	}
	savedOverviewRefreshing = true
	savedOverviewRefreshMu.Unlock()
	defer func() {
		savedOverviewRefreshMu.Lock()
		savedOverviewRefreshing = false
		savedOverviewRefreshMu.Unlock()
	}()

	overview, err := manager.GetEsimOverview()
	if err != nil {
		if isPhysicalSIMESIMProbeError(err) {
			forgetSavedESIMOverview()
		}
		return
	}
	saveESIMOverview(overview)
}

func triggerSavedESIMOverviewRefresh(manager *esim.Manager) {
	if manager == nil {
		return
	}
	savedOverviewRefreshMu.Lock()
	if savedOverviewRefreshing {
		savedOverviewRefreshMu.Unlock()
		return
	}
	savedOverviewRefreshing = true
	savedOverviewRefreshMu.Unlock()
	go func() {
		defer func() {
			savedOverviewRefreshMu.Lock()
			savedOverviewRefreshing = false
			savedOverviewRefreshMu.Unlock()
		}()
		overview, err := manager.GetEsimOverview()
		if err != nil {
			if isPhysicalSIMESIMProbeError(err) {
				forgetSavedESIMOverview()
			}
			return
		}
		saveESIMOverview(overview)
	}()
}

// quickESIMOverview answers from memory, else from the saved copy while the
// card is read in the background (refreshing true), else reads the card.
func quickESIMOverview(manager *esim.Manager) (*esim.EsimOverview, bool, error) {
	if overview := manager.CachedOverview(); overview != nil {
		saveESIMOverview(overview)
		return overview, false, nil
	}
	if saved := loadSavedESIMOverview(); saved != nil {
		triggerSavedESIMOverviewRefresh(manager)
		return saved, true, nil
	}
	overview, err := manager.GetEsimOverview()
	if err == nil {
		saveESIMOverview(overview)
	} else if isPhysicalSIMESIMProbeError(err) {
		forgetSavedESIMOverview()
	}
	return overview, false, err
}

// warmESIMOverview reads the card soon after the worker starts, so the eSIM
// page is ready before anyone opens it.
func warmESIMOverview(manager *esim.Manager) {
	time.Sleep(5 * time.Second)
	if manager.CachedOverview() == nil {
		refreshSavedESIMOverview(manager)
	}
}
