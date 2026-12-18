// --------------------------------------------------------------------------------------
// Riley - A High Performance Rasteriser for DIC UQ
// --------------------------------------------------------------------------------------

pub fn controlCount(comptime N: usize) usize {
    return if (N == 8) 9 else N;
}

// Native node order, with the tensor centre at index 8 for both quadratic quads.
pub fn controlAxis(comptime T: type, comptime N: usize, nodes: [N]T) [controlCount(N)]T {
    if (N == 4) return nodes;

    const corners = if (N == 6) 3 else 4;
    var controls: [controlCount(N)]T = undefined;
    for (0..corners) |ii| {
        const next = (ii + 1) % corners;
        controls[ii] = nodes[ii];
        controls[corners + ii] = 2 * nodes[corners + ii] - 0.5 * (nodes[ii] + nodes[next]);
    }
    if (N == 8 or N == 9) {
        const corner_sum = nodes[0] + nodes[1] + nodes[2] + nodes[3];
        const edge_sum = nodes[4] + nodes[5] + nodes[6] + nodes[7];
        controls[8] = if (N == 8)
            edge_sum - 0.75 * corner_sum
        else
            4 * nodes[8] - edge_sum + 0.25 * corner_sum;
    }
    return controls;
}
