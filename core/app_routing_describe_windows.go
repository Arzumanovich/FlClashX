//go:build windows

package core

// describePrograms reads each program's version resource; a program without
// one, or one that cannot be read, is left out.
func describePrograms(paths []string) map[string]programInfo {
	result := map[string]programInfo{}
	for _, path := range paths {
		if len(result) >= 200 {
			break
		}
		values := versionStrings(path, "FileDescription", "ProductName", "CompanyName")
		info := programInfo{
			Description: values["FileDescription"],
			Product:     values["ProductName"],
			Company:     values["CompanyName"],
		}
		if info.Description != "" || info.Product != "" {
			result[path] = info
		}
	}
	return result
}
