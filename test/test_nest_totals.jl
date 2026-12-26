@testsnippet NestTotals begin
    using JuMP

    qn_vars(M) = [v for v in JuMP.all_variables(jump_model(M)) if startswith(JuMP.name(v), "qn(")]
    qn_names(M) = sort(JuMP.name.(qn_vars(M)))

    nodes(N::MPSGE.Node) = vcat([N], [nodes(c) for c in MPSGE.children(N) if c isa MPSGE.Node]...)
    nodes(S::MPSGE.ScalarSector) = vcat(nodes(MPSGE.production(S).input), nodes(MPSGE.production(S).output))
    node(S, nest) = only(n for n in nodes(S) if MPSGE.name(n) == nest)

    feasible(m) = MPSGE.is_solved_and_feasible(m.M)
    same(p, n) = all(isapprox.(value.(p.vars), value.(n.vars); rtol = 1e-5, atol = 1e-6))
    differs(x, y) = any(.!isapprox.(x, y; rtol = 1e-3))
    all_free(M) = all(!has_lower_bound(v) && !has_upper_bound(v) && !is_fixed(v) for v in qn_vars(M))

    # Variables of the cost row of a nest
    expr_vars(x::Number) = JuMP.VariableRef[]
    expr_vars(x::JuMP.VariableRef) = [x]
    expr_vars(x::JuMP.AffExpr) = collect(keys(x.terms))
    expr_vars(x::JuMP.QuadExpr) = vcat(expr_vars(x.aff), [p.a for p in keys(x.terms)], [p.b for p in keys(x.terms)])
    expr_vars(x::JuMP.NonlinearExpr) = vcat(JuMP.VariableRef[], [expr_vars(a) for a in x.args]...)
    function row(N::MPSGE.Node, v)
        jm = jump_model(MPSGE.model(N))
        for c in all_constraints(jm; include_variable_in_set_constraints = false)
            f = constraint_object(c).func
            if f isa AbstractVector && length(f) == 2 && expr_vars(f[2]) == [v]
                return f[1]
            end
        end
        error("no row for nest $(MPSGE.name(N))")
    end
    row_vars(N::MPSGE.Node) = expr_vars(row(N, N.cost_function_virtual))
    qn_row_vars(N::MPSGE.Node) = expr_vars(row(N, N.quantity_virtual))

    # The (Cobb-Douglas, CES) branches of a parameter-elasticity cost row
    find_ifelse(x) = nothing
    function find_ifelse(x::JuMP.NonlinearExpr)
        x.head == :ifelse && return x
        for a in x.args
            r = find_ifelse(a)
            isnothing(r) || return r
        end
        return nothing
    end
    function branch_vars(N::MPSGE.Node)
        e = find_ifelse(row(N, N.cost_function_virtual))
        return expr_vars(e.args[2]), expr_vars(e.args[3])
    end

    # X: CES over CES, Y: CES over Cobb-Douglas, W: one CES nest
    function build(; param::Bool, aval = 1.0, bval = 1.0, auxval = 1.0, tl = 0.25)
        M = MPSGEModel()
        @parameter(M, TL, tl)
        if param
            @parameter(M, a, aval)
            @parameter(M, b, bval)
            @parameter(M, aux_target, auxval)
            @auxiliary(M, AUX, start = auxval)
        else
            a = aval
            b = bval
            AUX = auxval
        end

        @sectors(M, begin
            X
            Y
            W
        end)
        @commodities(M, begin
            PX
            PY
            PL
            PK
            PW
        end)
        @consumer(M, C)

        @production(M, X, [t = 0, s = 0.5, va => s = 2], begin
            @output(PX, 120, t)
            @input(PY, 20, s)
            @input(PL, 40*a, va, taxes = [Tax(C, TL)], reference_price = 1.25)
            @input(PK, 50*AUX, va)
        end)

        @production(M, Y, [t = 0, s = 0.5, va => s = 1], begin
            @output(PY, 120, t)
            @input(PX, 20*a, s)
            @input(PL, 60, va)
            @input(PK, 40*a, va)
        end)

        @production(M, W, [t = 0, s = 0.7], begin
            @output(PW, 200*b, t)
            @input(PX, 100*b, s)
            @input(PY, 100*b, s)
        end)

        @demand(M, C, begin
            @final_demand(PW, 200)
            @endowment(PL, 100)
            @endowment(PK, 90)
        end)

        if param
            @aux_constraint(M, AUX, AUX - aux_target)
        end

        set_silent(M)
        vars = [X, Y, W, PX, PY, PL, PK, PW, C]
        return param ? (; M, vars, TL, PW, a, b, aux_target, X, Y, W) : (; M, vars, TL, PW)
    end

    # Z: indexed nests, T: two outputs, E: parameter elasticity, D: Cobb-Douglas
    function build_more(; param::Bool, aval = 1.0)
        M = MPSGEModel()
        I = [:a, :b]
        @parameter(M, sig, 0.8)
        if param
            @parameter(M, a, aval)
        else
            a = aval
        end
        @sectors(M, begin
            Z
            T
            E
            D
        end)
        @commodities(M, begin
            PZ
            PA
            PB
            PE
            PD
            PL
            PK
        end)
        @commodity(M, PF[i = I])
        @commodity(M, PG[i = I])
        @consumer(M, C)

        d = Dict(:a => 20, :b => 30)
        @production(M, Z, [t = 0, s = 0.5, va[i = I] => s = 2], begin
            @output(PZ, 100, t)
            @input(PK, 30, s)
            @input(PF[i = I], d[i]*a, va[i])
            @input(PG[i = I], 10*a, va[i])
        end)
        @production(M, T, [t = 2, s = 0.5], begin
            @output(PA, 60*a, t)
            @output(PB, 40*a, t)
            @input(PL, 50, s)
            @input(PK, 50, s)
        end)
        @production(M, E, [t = 0, s = sig], begin
            @output(PE, 100, t)
            @input(PL, 50*a, s)
            @input(PK, 50*a, s)
        end)
        @production(M, D, [t = 0, s = 1], begin
            @output(PD, 100, t)
            @input(PL, 40*a, s)
            @input(PK, 60*a, s)
        end)

        @demand(M, C, begin
            @final_demand(PZ, 100)
            @final_demand(PA, 60)
            @final_demand(PB, 40)
            @final_demand(PE, 100)
            @final_demand(PD, 100)
            @endowment(PL, 140)
            @endowment(PK, 190)
            @endowment(PF[i = I], d[i])
            @endowment(PG[i = I], 10)
        end)

        set_silent(M)
        vars = [Z, T, E, D, PZ, PA, PB, PE, PD, PL, PK, PF[:a], PF[:b], PG[:a], PG[:b], C]
        return param ? (; M, vars, sig, PL, a, Z, T, E, D) : (; M, vars, sig, PL)
    end
end


@testitem "Nest totals: which nests get one" setup = [NestTotals] begin
    P = build(param = true)
    N = build(param = false)

    @test isempty(qn_names(N.M))
    @test qn_names(P.M) == ["qn(W, :s)", "qn(W, :t)", "qn(X, :s)", "qn(X, :va)", "qn(Y, :s)", "qn(Y, :va)"]
    @test all_free(P.M)

    P = build_more(param = true)
    N = build_more(param = false)

    @test isempty(qn_names(N.M))
    @test qn_names(P.M) == ["qn(D, :s)", "qn(E, :s)", "qn(T, :t)", "qn(Z, :s)", "qn(Z, :va[a])", "qn(Z, :va[b])"]

    @test all_free(P.M)
end


@testitem "Nest totals: start values" setup = [NestTotals] begin
    P = build(param = true)
    N = [n for S in (P.X, P.Y, P.W) for n in nodes(S) if !isnothing(n.quantity_virtual)]
    @test length(N) == 6

    before = [start_value(n.quantity_virtual) for n in N]
    @test before ≈ [value(start_value, MPSGE.quantity(n)) for n in N]

    set_value!(P.a, 1.3)
    set_value!(P.b, 0.8)
    MPSGE.update_internal_start_values!(P.M)

    after = [start_value(n.quantity_virtual) for n in N]
    @test after ≈ [value(start_value, MPSGE.quantity(n)) for n in N]
    @test all(!(x ≈ y) for (x, y) in zip(before, after))
end


@testitem "Nest totals: CES rows read qn" setup = [NestTotals] begin
    P = build_more(param = true)
    qn(S, nest) = node(S, nest).quantity_virtual

    a = MPSGE.get_variable(P.a)
    va = [qn(P.Z, Symbol("va[a]")), qn(P.Z, Symbol("va[b]"))]

    # CES: own total and the child nests' totals, no explicit sums
    r = row_vars(node(P.Z, :s))
    @test qn(P.Z, :s) in r
    @test issubset(va, r)
    @test !(a in r)
    @test va[1] in row_vars(node(P.Z, Symbol("va[a]")))
    # qn row: the children's totals, no explicit sums
    r = qn_row_vars(node(P.Z, :s))
    @test issubset(va, r)
    @test !(a in r)
    @test a in qn_row_vars(node(P.Z, Symbol("va[a]")))
    # Output nest
    @test qn(P.T, :t) in row_vars(node(P.T, :t))
    # Parameter elasticity: explicit Cobb-Douglas branch, CES branch reads the total
    cd, ces = branch_vars(node(P.E, :s))
    @test isempty(intersect(cd, qn_vars(P.M)))
    @test qn(P.E, :s) in ces
    # Cobb-Douglas
    @test isempty(intersect(row_vars(node(P.D, :s)), qn_vars(P.M)))
    # Public queries keep explicit quantities
    for f in (cost_function(P.Z), unit_cost_function(P.Z), revenue_function(P.T), cost_function(P.Z, Symbol("va[a]")),
              cost_function(P.E), unit_cost_function(P.E),
              compensated_demand(P.Z, P.vars[11]), compensated_demand(P.T, P.vars[6]))
        @test isempty(intersect(expr_vars(f), qn_vars(P.M)))
    end
end


@testitem "Nest totals: same solution as numeric quantities" setup = [NestTotals] begin
    P = build(param = true)
    N = build(param = false)

    solve!(P.M; cumulative_iteration_limit = 0)
    solve!(N.M; cumulative_iteration_limit = 0)
    @test feasible(P)
    @test feasible(N)
    bench = value.(P.vars)

    # Tax counterfactual
    for m in (P, N)
        fix(m.PW, 1)
        set_value!(m.TL, 0.5)
        solve!(m.M)
    end
    @test feasible(P)
    @test feasible(N)
    @test same(P, N)
    tax = value.(P.vars)
    @test differs(tax, bench)

    # Quantity counterfactual
    set_value!(P.a, 1.3)
    set_value!(P.b, 0.8)
    set_value!(P.aux_target, 1.5)
    solve!(P.M)

    N2 = build(param = false, aval = 1.3, bval = 0.8, auxval = 1.5, tl = 0.5)
    fix(N2.PW, 1)
    solve!(N2.M)

    @test feasible(P)
    @test feasible(N2)
    @test same(P, N2)
    @test differs(value.(P.vars), tax)
end


@testitem "Nest totals: indexed nests, output nests, parameter and Cobb-Douglas roots" setup = [NestTotals] begin
    P = build_more(param = true)
    N = build_more(param = false)

    solve!(P.M; cumulative_iteration_limit = 0)
    solve!(N.M; cumulative_iteration_limit = 0)
    @test feasible(P)
    @test feasible(N)

    set_value!(P.a, 1.3)
    N2 = build_more(param = false, aval = 1.3)
    sols = []
    # sig = 1 selects the Cobb-Douglas branch of E
    for sigma in (0.8, 1.0, 1.6)
        for m in (P, N2)
            fix(m.PL, 1)
            set_value!(m.sig, sigma)
            solve!(m.M)
        end
        @test feasible(P)
        @test feasible(N2)
        @test same(P, N2)
        push!(sols, value.(P.vars))
    end
    @test differs(sols[1], sols[2])
    @test differs(sols[2], sols[3])
end


@testitem "Nest totals: indexed production and pruning" setup = [NestTotals] begin
    function build_indexed(; param::Bool, scale = Dict(:x => 1.0, :y => 1.0))
        M = MPSGEModel()
        I = [:x, :y]
        if param
            @parameter(M, q[i = I], scale[i])
            @parameter(M, zero_q, 0.0)
        else
            q = scale
            zero_q = 0.0
        end
        @sector(M, Y[i = I])
        @sector(M, U)
        @commodity(M, PC[i = I])
        @commodities(M, begin
            PU
            PL
            PK
        end)
        @consumer(M, C)

        for i in I
            @production(M, Y[i], [t = 0, s = 0.5, z => s = 0, w => s = 0], begin
                @output(PC[i], 110, t)
                @input(PL, 60*q[i], s)
                @input(PK, 40*q[i], s)
                @input(PU, 10*zero_q, s)   # pruned
                @input(PL, 10, z)
                @input(PK, 5*zero_q, z)    # pruned: z becomes numeric
                @input(PK, 5*zero_q, w)    # w is pruned
            end)
        end

        @production(M, U, [t = 0, s = 2], begin
            @output(PU, 220, t)
            @input(PC[:x], 110, s)
            @input(PC[:y], 110, s)
        end)

        @demand(M, C, begin
            @final_demand(PU, 220)
            @endowment(PL, 140)
            @endowment(PK, 80)
        end)

        set_silent(M)
        fix(PU, 1)
        return (; M, vars = [Y[:x], Y[:y], U, PC[:x], PC[:y], PU, PL, PK, C], Y, q)
    end

    P = build_indexed(param = true)
    N = build_indexed(param = false)

    @test qn_names(P.M) == ["qn(Y[x], :s)", "qn(Y[y], :s)"]
    @test isempty(qn_names(N.M))
    @test all_free(P.M)
    @test all(sort(MPSGE.name.(nodes(P.Y[i]))) == [:s, :t, :z] for i in [:x, :y])

    solve!(P.M; cumulative_iteration_limit = 0)
    solve!(N.M; cumulative_iteration_limit = 0)
    @test feasible(P)
    @test feasible(N)
    bench = value.(P.vars)

    set_value!(P.q[:x], 1.4)
    set_value!(P.q[:y], 0.7)
    solve!(P.M)

    N2 = build_indexed(param = false, scale = Dict(:x => 1.4, :y => 0.7))
    solve!(N2.M)

    @test feasible(P)
    @test feasible(N2)
    @test same(P, N2)
    @test differs(value.(P.vars), bench)
end


@testitem "Nest totals: mixed elasticities" setup = [NestTotals] begin
    # s: CES            children m, c, P7
    # m: parameter      children k, P3
    # c: Cobb-Douglas   children d, P6
    # k, d: CES
    function build_mixed(; param::Bool, aval = 1.0, rval = 1.0)
        M = MPSGEModel()
        @parameter(M, sig, 0.8)
        if param
            @parameter(M, a, aval)
            @parameter(M, r, rval)
        else
            a = aval
            r = rval
        end
        @sector(M, X)
        @commodity(M, P[i = 1:7])
        @commodity(M, PX)
        @consumer(M, C)

        @production(M, X, [t = 0, s = 0.5, m => s = sig, c => s = 1, k => m = 2, d => c = 0.3], begin
            @output(PX, 130, t)
            @input(P[1], 30*a, k)
            @input(P[2], 20, k, reference_price = r)
            @input(P[3], 10*a, m)
            @input(P[4], 15*a, d)
            @input(P[5], 25*a^3, d)
            @input(P[6], 20, c)
            @input(P[7], 10*a, s)
        end)

        endow = [30, 20, 10, 15, 25, 20, 10]
        @demand(M, C, begin
            @final_demand(PX, 130)
            @endowment(P[i = 1:7], endow[i])
        end)

        set_silent(M)
        vars = [X; PX; [P[i] for i in 1:7]; C]
        return param ? (; M, vars, sig, PX, a, r, X) : (; M, vars, sig, PX)
    end

    P = build_mixed(param = true)
    N = build_mixed(param = false)

    @test qn_names(P.M) == ["qn(X, :c)", "qn(X, :d)", "qn(X, :k)", "qn(X, :m)", "qn(X, :s)"]
    @test isempty(qn_names(N.M))
    @test all_free(P.M)

    qn(nest) = node(P.X, nest).quantity_virtual
    # m, parameter elasticity over the CES nest k
    cd, ces = branch_vars(node(P.X, :m))
    @test isempty(intersect(cd, qn_vars(P.M)))
    @test issubset([qn(:m), qn(:k)], ces)
    # c, Cobb-Douglas over the CES nest d
    @test isempty(intersect(row_vars(node(P.X, :c)), qn_vars(P.M)))
    # qn rows read the child nests' totals
    @test qn(:k) in qn_row_vars(node(P.X, :m))
    @test qn(:d) in qn_row_vars(node(P.X, :c))
    @test issubset([qn(:m), qn(:c)], qn_row_vars(node(P.X, :s)))

    solve!(P.M; cumulative_iteration_limit = 0)
    solve!(N.M; cumulative_iteration_limit = 0)
    @test feasible(P)
    @test feasible(N)

    set_value!(P.a, 1.3)
    set_value!(P.r, 1.2)
    N2 = build_mixed(param = false, aval = 1.3, rval = 1.2)
    sols = []
    # sig = 1 selects the Cobb-Douglas branch of m
    for sigma in (0.8, 1.0, 1.6)
        for m in (P, N2)
            fix(m.PX, 1)
            set_value!(m.sig, sigma)
            solve!(m.M)
        end
        @test feasible(P)
        @test feasible(N2)
        @test same(P, N2)
        push!(sols, value.(P.vars))
    end
    @test differs(sols[1], sols[2])
    @test differs(sols[2], sols[3])
end
