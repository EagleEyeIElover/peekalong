import Foundation

func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }

/// Extremum over a window of ±`radius` samples, in O(n). `>` gives the maximum, `<` the minimum.
func sliding(_ a: [Double], _ radius: Int, _ better: (Double, Double) -> Bool) -> [Double] {
    var out = a, queue: [Int] = [], head = 0, next = 0
    for i in a.indices {
        while next <= min(i + radius, a.count - 1) {
            while queue.count > head, !better(a[queue[queue.count - 1]], a[next]) { queue.removeLast() }
            queue.append(next)
            next += 1
        }
        while queue[head] < i - radius { head += 1 }
        out[i] = a[queue[head]]
    }
    return out
}

/// Four box filters in a row, close to a cubic B-spline. Reaches ±4·`radius` samples and has no lag.
func smooth(_ input: [Double], _ radius: Int) -> [Double] {
    guard !input.isEmpty, radius > 0 else { return input }
    var a = input
    let n = a.count
    for _ in 0..<4 {
        var out = a, sum = 0.0
        for k in -radius...radius { sum += a[min(max(k, 0), n - 1)] }
        for i in 0..<n {
            out[i] = sum / Double(2 * radius + 1)
            sum += a[min(i + radius + 1, n - 1)] - a[max(i - radius, 0)]
        }
        a = out
    }
    return a
}

/// The larger of the x and y extents covered within ±`radius` samples.
func extent(_ c: [V2], _ radius: Int) -> [Double] {
    let perAxis = (0..<2).map { k -> [Double] in
        let v = c.map { $0[k] }
        return zip(sliding(v, radius, >), sliding(v, radius, <)).map { $0 - $1 }
    }
    return zip(perAxis[0], perAxis[1]).map { max($0, $1) }
}
