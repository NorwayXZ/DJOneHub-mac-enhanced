package esim

import (
	"bytes"
	"errors"
	"fmt"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/damonto/euicc-go/bertlv"
	"github.com/damonto/euicc-go/lpa"
	sgp22 "github.com/damonto/euicc-go/v2"
)

func TestOpLockConcurrentReadWriteNoRaceOrInterleave(t *testing.T) {
	mgr := newManagerWithChannelFactory("dev-stress", func(aid []byte) (*lpa.Client, error) {
		if !bytes.Equal(aid, AIDs[0]) {
			return nil, fmt.Errorf("unsupported AID %X", aid)
		}
		return &lpa.Client{APDU: fakeProfileOperationTransmitter{
			eid: []byte{0x89, 0x04, 0x40, 0x45, 0x84, 0x67, 0x27, 0x49},
		}}, nil
	}, nil, nil, nil)
	mgr.closeClient = func(client *lpa.Client) error { return nil }
	mgr.readQueueWaitTimeout = 2 * time.Second

	var inRead atomic.Int32
	var inWrite atomic.Int32
	var violations atomic.Int32

	const workers = 8
	const iters = 30
	var wg sync.WaitGroup

	// Concurrent write operations via both lockWriteOperation and lockOperation.
	for w := 0; w < workers; w++ {
		wg.Add(1)
		go func(id int) {
			defer wg.Done()
			for i := 0; i < iters; i++ {
				var unlock func()
				if (id+i)%2 == 0 {
					unlock = mgr.lockWriteOperation("stress_write")
				} else {
					var err error
					unlock, err = mgr.lockOperation("stress_lock_op")
					if err != nil {
						t.Errorf("lockOperation failed unexpectedly: %v", err)
						return
					}
				}
				if inWrite.Add(1) != 1 {
					violations.Add(1)
				}
				if inRead.Load() != 0 {
					violations.Add(1)
				}
				time.Sleep(200 * time.Microsecond)
				inWrite.Add(-1)
				unlock()
			}
		}(w)
	}

	// Concurrent read scans via forEachEUICC.
	for r := 0; r < workers; r++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < iters; i++ {
				err := mgr.forEachEUICC(func(client *lpa.Client, aid []byte, eidStr string) error {
					inRead.Add(1)
					defer inRead.Add(-1)
					if inWrite.Load() != 0 {
						violations.Add(1)
					}
					time.Sleep(150 * time.Microsecond)
					return nil
				})
				if err != nil {
					t.Errorf("forEachEUICC failed unexpectedly: %v", err)
					return
				}
			}
		}()
	}

	wg.Wait()
	if violations.Load() != 0 {
		t.Fatalf("detected %d read/write or write/write interleaving violations", violations.Load())
	}
}

func TestOpLockTimeoutUnblocksWaitingReaders(t *testing.T) {
	mgr := newTestManagerWithOverviewLoader(nil)
	mgr.readQueueWaitTimeout = 40 * time.Millisecond

	releaseRead, err := mgr.acquireReadOperation()
	if err != nil {
		t.Fatalf("acquireReadOperation() error = %v", err)
	}

	// Timed writer should fail with ErrOperationInProgress while read is active,
	// and decrement waitingWriters so subsequent readers are not blocked.
	if err := mgr.acquireOperationLock(); !errors.Is(err, ErrOperationInProgress) {
		releaseRead()
		t.Fatalf("acquireOperationLock() error = %v, want ErrOperationInProgress", err)
	}

	releaseRead2, err := mgr.acquireReadOperation()
	if err != nil {
		releaseRead()
		t.Fatalf("second acquireReadOperation() after timed-out writer error = %v", err)
	}
	releaseRead2()
	releaseRead()
}

func TestRetryNotificationEmptyAIDResolvesCandidateAID(t *testing.T) {
	iccid, err := sgp22.NewICCID("8986001234567890123")
	if err != nil {
		t.Fatalf("NewICCID() error=%v", err)
	}
	pending := &sgp22.PendingNotification{
		PendingNotification: bertlv.NewValue(bertlv.ContextSpecific.Primitive(0), []byte{0x01}),
		Notification: &sgp22.NotificationMetadata{
			SequenceNumber:             42,
			ProfileManagementOperation: sgp22.NotificationEventInstall,
			ICCID:                      iccid,
			Address:                    "install.example.com",
		},
	}

	var tried [][]byte
	mgr := newManagerWithChannelFactory("dev-esim", func(aid []byte) (*lpa.Client, error) {
		if len(aid) == 0 {
			t.Fatal("createLPAWithAID received nil/empty AID")
		}
		tried = append(tried, append([]byte(nil), aid...))
		if bytes.Equal(aid, AIDs[1]) {
			client, _ := newTestNotificationClient(
				[]*sgp22.NotificationMetadata{{SequenceNumber: 42, ProfileManagementOperation: sgp22.NotificationEventInstall, ICCID: iccid, Address: "install.example.com"}},
				map[sgp22.SequenceNumber][]*sgp22.PendingNotification{42: {pending}},
				nil,
				nil,
			)
			return client, nil
		}
		return nil, fmt.Errorf("unsupported AID %X", aid)
	}, nil, nil, nil)
	mgr.closeClient = func(client *lpa.Client) error { return nil }

	if err := mgr.RetryNotification(42, ""); err != nil {
		t.Fatalf("RetryNotification(42, \"\") error = %v", err)
	}
	if len(tried) != 2 || !bytes.Equal(tried[1], AIDs[1]) {
		t.Fatalf("tried AIDs count=%d, want hit on AIDs[1]", len(tried))
	}
}

func TestPhysicalSIMNegativeCachePerICCID(t *testing.T) {
	var currentICCID atomic.Value
	currentICCID.Store("8986001234567890123")
	var loads atomic.Int32
	physErr := errors.New("未发现任何 eUICC: AT+CCHO failed: ERROR")

	mgr := newTestManagerWithOverviewLoader(func() (*EsimOverview, error) {
		loads.Add(1)
		return nil, physErr
	})
	mgr.iccidProvider = func() string {
		v, _ := currentICCID.Load().(string)
		return v
	}

	if _, err := mgr.GetEsimOverview(); !errors.Is(err, physErr) {
		t.Fatalf("first GetEsimOverview() err = %v, want %v", err, physErr)
	}
	if loads.Load() != 1 {
		t.Fatalf("loads = %d, want 1", loads.Load())
	}

	// Second call with same ICCID should hit negative physical_sim cache without probing.
	if _, err := mgr.GetEsimOverview(); !errors.Is(err, physErr) {
		t.Fatalf("second GetEsimOverview() err = %v, want %v", err, physErr)
	}
	if loads.Load() != 1 {
		t.Fatalf("loads after cached physical_sim = %d, want 1", loads.Load())
	}

	// Swapping to a new SIM ICCID must bypass the old ICCID's negative cache.
	currentICCID.Store("8986009999999999999")
	if _, err := mgr.GetEsimOverview(); !errors.Is(err, physErr) {
		t.Fatalf("third GetEsimOverview() err = %v, want %v", err, physErr)
	}
	if loads.Load() != 2 {
		t.Fatalf("loads after ICCID swap = %d, want 2", loads.Load())
	}

	// RefreshOverview clears negative cache and forces a fresh probe.
	_ = mgr.RefreshOverview()
	if loads.Load() != 3 {
		t.Fatalf("loads after RefreshOverview = %d, want 3", loads.Load())
	}
}
