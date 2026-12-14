import Foundation

// Petite algèbre linéaire pour le détecteur de repas Kalman + CUSUM (matrices 10 × 10 au plus). Sans dépendance :
// le paquet reste sans bibliothèque externe. Matrices denses, rangées par lignes.

struct Matrix: Equatable, Sendable {
    let rows: Int
    let cols: Int
    var values: [Double]

    init(rows: Int, cols: Int, values: [Double]? = nil) {
        self.rows = rows
        self.cols = cols
        self.values = values ?? Array(repeating: 0, count: rows * cols)
    }

    static func identity(_ n: Int) -> Matrix {
        var m = Matrix(rows: n, cols: n)
        for i in 0..<n { m[i, i] = 1 }
        return m
    }

    static func diagonal(_ d: [Double]) -> Matrix {
        var m = Matrix(rows: d.count, cols: d.count)
        for (i, v) in d.enumerated() { m[i, i] = v }
        return m
    }

    subscript(i: Int, j: Int) -> Double {
        get { values[i * cols + j] }
        set { values[i * cols + j] = newValue }
    }

    var transposed: Matrix {
        var t = Matrix(rows: cols, cols: rows)
        for i in 0..<rows { for j in 0..<cols { t[j, i] = self[i, j] } }
        return t
    }

    static func + (a: Matrix, b: Matrix) -> Matrix {
        Matrix(rows: a.rows, cols: a.cols, values: zip(a.values, b.values).map(+))
    }

    static func - (a: Matrix, b: Matrix) -> Matrix {
        Matrix(rows: a.rows, cols: a.cols, values: zip(a.values, b.values).map(-))
    }

    static func * (a: Matrix, s: Double) -> Matrix {
        Matrix(rows: a.rows, cols: a.cols, values: a.values.map { $0 * s })
    }

    static func * (a: Matrix, b: Matrix) -> Matrix {
        precondition(a.cols == b.rows)
        var c = Matrix(rows: a.rows, cols: b.cols)
        for i in 0..<a.rows {
            for k in 0..<a.cols {
                let aik = a[i, k]
                if aik == 0 { continue }
                for j in 0..<b.cols { c.values[i * b.cols + j] += aik * b.values[k * b.cols + j] }
            }
        }
        return c
    }

    func multiply(_ v: [Double]) -> [Double] {
        (0..<rows).map { i in (0..<cols).reduce(0) { $0 + self[i, $1] * v[$1] } }
    }

    /// Norme 1 (plus grande somme de colonne).
    var norm1: Double {
        (0..<cols).map { j in (0..<rows).reduce(0) { $0 + abs(self[$1, j]) } }.max() ?? 0
    }

    /// Inverse par Gauss-Jordan avec pivot partiel ; nil si singulière.
    var inverse: Matrix? {
        precondition(rows == cols)
        let n = rows
        var a = self
        var inv = Matrix.identity(n)
        for col in 0..<n {
            guard let pivot = (col..<n).max(by: { abs(a[$0, col]) < abs(a[$1, col]) }), abs(a[pivot, col]) > 1e-14 else {
                return nil
            }
            if pivot != col {
                for j in 0..<n {
                    a.values.swapAt(col * n + j, pivot * n + j)
                    inv.values.swapAt(col * n + j, pivot * n + j)
                }
            }
            let p = a[col, col]
            for j in 0..<n { a[col, j] /= p; inv[col, j] /= p }
            for i in 0..<n where i != col {
                let f = a[i, col]
                if f == 0 { continue }
                for j in 0..<n { a[i, j] -= f * a[col, j]; inv[i, j] -= f * inv[col, j] }
            }
        }
        return inv
    }

    /// Exponentielle de matrice : mise à l'échelle et élévation au carré, puis série de Taylor (ordre 18).
    var exponential: Matrix {
        precondition(rows == cols)
        let norm = norm1
        let squarings = norm > 0.5 ? Int(ceil(log2(norm / 0.5))) : 0
        let scaled = self * (1 / pow(2, Double(squarings)))
        var result = Matrix.identity(rows)
        var term = Matrix.identity(rows)
        for k in 1...18 {
            term = term * scaled * (1 / Double(k))
            result = result + term
        }
        for _ in 0..<squarings { result = result * result }
        return result
    }

    /// Bloc [r0 ..< r0+nr, c0 ..< c0+nc].
    func block(_ r0: Int, _ c0: Int, _ nr: Int, _ nc: Int) -> Matrix {
        var m = Matrix(rows: nr, cols: nc)
        for i in 0..<nr { for j in 0..<nc { m[i, j] = self[r0 + i, c0 + j] } }
        return m
    }

    /// Symétrisée (évite la dérive numérique des covariances).
    var symmetrized: Matrix { (self + transposed) * 0.5 }
}
