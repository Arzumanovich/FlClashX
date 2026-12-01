package core

import (
	"strings"

	"github.com/metacubex/mihomo/tunnel/statistic"
)

// ConnectionHosts lists the open connections as "id<TAB>host" lines, the host
// being the domain the connection asked for, or its address when there was
// none. The iOS daily summary reads this every minute; a full getConnections
// snapshot would cost the extension more memory than it can spare.
func ConnectionHosts() string {
	var builder strings.Builder
	statistic.DefaultManager.Range(func(c statistic.Tracker) bool {
		info := c.Info()
		if info == nil || info.Metadata == nil {
			return true
		}
		host := info.Metadata.Host
		if host == "" && info.Metadata.DstIP.IsValid() {
			host = info.Metadata.DstIP.String()
		}
		if host == "" {
			return true
		}
		builder.WriteString(info.UUID.String())
		builder.WriteByte('\t')
		builder.WriteString(host)
		builder.WriteByte('\n')
		return true
	})
	return builder.String()
}
