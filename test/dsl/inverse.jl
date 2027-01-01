# The inverse of a matrix that changes with time, used in the rates of stocks.
const a = Dim{:a}([:x, :y, :z])
const a1 = Dim{:a1}([:x, :y, :z])

inverse = @equations begin
    @parameters begin
        m[a, a1] = [0.1 0.2 0.0; 0.0 0.1 0.3; 0.2 0.0 0.1], [unit = NoUnits]
        v[a] = [1.0, 2.0, 3.0], [unit = NoUnits]
        rate = 0.05, [unit = u"s^-1"]
    end
    @variables begin
        s(t)[a], [unit = NoUnits, description = "a stock the matrix grows with"]
        ia(t)[a, a1], [unit = NoUnits, description = "I - m s, at every step"]
        inv_ia(t)[a1, a], [unit = NoUnits, description = "its inverse"]
        product(t)[a1], [unit = NoUnits, description = "the inverse times a vector"]
    end

    ∂t(s) ~ rate .* set(product, :a1 => :a)
    s(t₀) ~ v
    ia ~ I - m .* s
    inv_ia ~ inv(ia)
    product ~ inv_ia * v
end

Model(inverse; time = 0:0.25:4, time_unit = u"s")
