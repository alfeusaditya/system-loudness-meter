func fmt(_ v: Double, digits: Int = 1) -> String { v.isFinite ? String(format: "%.\(digits)f", v) : "-inf" }
