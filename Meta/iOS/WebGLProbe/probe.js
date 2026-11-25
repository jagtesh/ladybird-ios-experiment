(function () {
    'use strict';
    var canvas = document.getElementById('surface');
    var status = document.getElementById('status');
    var options = new URLSearchParams(location.search);
    var run = options.get('run');
    var width = Number(options.get('width') || 256);
    var height = Number(options.get('height') || 256);
    var attachment = options.get('attachment') || 'none';
    if (!run || !/^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$/.test(run) ||
        !Number.isInteger(width) || width < 64 || width > 2048 ||
        !Number.isInteger(height) || height < 64 || height > 2048 ||
        ['none', 'texture', 'depth'].indexOf(attachment) === -1 ||
        (options.has('default-context') && options.get('default-context') !== '1')) {
        status.textContent = 'Provide ?run=NAME and optionally &width=256&height=256&attachment=none|texture|depth&default-context=1';
        return;
    }
    canvas.width = width;
    canvas.height = height;
    var wallStart = performance.now();
    var result = {
        fixture: 'webgl1-v1', run: run, attachment: attachment, defaultContext: options.has('default-context'),
        userAgent: navigator.userAgent, stage: 'context',
        framebuffer: [canvas.width, canvas.height],
        workload: 'one clear and one uniform-animated triangle per callback; no timed readback',
        warmupFrames: 30, measuredIntervals: 120
    };
    var done = false;
    var timer = setTimeout(function () { finish('Timed out at ' + result.stage); }, 15000);

    function finish(error) {
        if (done) return;
        done = true;
        clearTimeout(timer);
        result.elapsedMs = performance.now() - wallStart;
        result.pass = !error;
        if (error) result.error = String(error);
        var payload = JSON.stringify(result, null, 2);
        status.textContent = payload;
        try {
            var request = new XMLHttpRequest();
            request.open('POST', '/result', true);
            request.setRequestHeader('Content-Type', 'application/json');
            request.timeout = 5000;
            request.onerror = request.ontimeout = function () { status.textContent += '\nResult upload failed'; };
            request.onload = function () { status.textContent += '\nUpload HTTP ' + request.status; };
            request.send(payload);
        } catch (uploadError) {
            status.textContent += '\nResult upload failed: ' + uploadError;
        }
    }

    try {
        var gl = canvas.getContext('webgl', result.defaultContext ? {} : {
            alpha: false, antialias: false, depth: false, stencil: false,
            premultipliedAlpha: false, preserveDrawingBuffer: false
        });
        if (!gl) throw new Error('getContext("webgl") returned null');
        canvas.addEventListener('webglcontextlost', function () { finish('WebGL context lost'); });
        result.context = {
            version: gl.getParameter(gl.VERSION), renderer: gl.getParameter(gl.RENDERER),
            shadingLanguage: gl.getParameter(gl.SHADING_LANGUAGE_VERSION),
            drawingBuffer: [gl.drawingBufferWidth, gl.drawingBufferHeight]
        };
        result.stage = 'shaders';
        function shader(type, source) {
            var object = gl.createShader(type);
            gl.shaderSource(object, source);
            gl.compileShader(object);
            if (!gl.getShaderParameter(object, gl.COMPILE_STATUS))
                throw new Error(gl.getShaderInfoLog(object) || 'Shader compilation failed');
            return object;
        }
        var program = gl.createProgram();
        gl.attachShader(program, shader(gl.VERTEX_SHADER,
            'attribute vec2 point; uniform float shift; uniform float z; void main(){gl_Position=vec4(point+vec2(shift,0.0),z,1.0);}'));
        gl.attachShader(program, shader(gl.FRAGMENT_SHADER,
            'precision mediump float; uniform vec4 color; void main(){gl_FragColor=color;}'));
        gl.linkProgram(program);
        if (!gl.getProgramParameter(program, gl.LINK_STATUS))
            throw new Error(gl.getProgramInfoLog(program) || 'Program link failed');
        gl.useProgram(program);

        result.stage = 'triangle readback';
        var buffer = gl.createBuffer();
        gl.bindBuffer(gl.ARRAY_BUFFER, buffer);
        gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-0.75,-0.75, 0.75,-0.75, 0,0.75]), gl.STATIC_DRAW);
        var point = gl.getAttribLocation(program, 'point');
        var shift = gl.getUniformLocation(program, 'shift');
        var z = gl.getUniformLocation(program, 'z');
        var color = gl.getUniformLocation(program, 'color');
        gl.uniform4f(color, 1, 0, 0, 1);
        gl.enableVertexAttribArray(point);
        gl.vertexAttribPointer(point, 2, gl.FLOAT, false, 0, 0);
        gl.viewport(0, 0, gl.drawingBufferWidth, gl.drawingBufferHeight);
        gl.clearColor(0, 0, 1, 1);
        function draw(x) {
            gl.clear(gl.COLOR_BUFFER_BIT);
            gl.uniform1f(shift, x);
            gl.drawArrays(gl.TRIANGLES, 0, 3);
        }
        function pixel(x, y) {
            var bytes = new Uint8Array(4);
            gl.readPixels(x, y, 1, 1, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
            return Array.prototype.slice.call(bytes);
        }
        var red = '255,0,0,255', blue = '0,0,255,255';
        var w = gl.drawingBufferWidth, h = gl.drawingBufferHeight;
        if (w !== width || h !== height) throw new Error('Drawing buffer size differs from request');
        draw(0);
        result.triangle = pixel(w >> 1, h >> 1);
        result.background = pixel(2, 2);
        // The triangle is wider near the bottom. Sample the same x twice to detect vertical flips.
        result.lower = pixel(Math.floor(w * 0.27), Math.floor(h * 0.23));
        result.upper = pixel(Math.floor(w * 0.27), Math.floor(h * 0.77));
        if (result.triangle.join() !== red || result.background.join() !== blue ||
            result.lower.join() !== red || result.upper.join() !== blue)
            throw new Error('Triangle or asymmetric pixel samples differ');

        // Odd RGBA width with PACK_ALIGNMENT=8 leaves four padding bytes between rows.
        // Read across the center of both rows and verify that the intervening padding is untouched.
        var span = Math.min(257, w - 2) | 1;
        var stride = span * 4 + 4;
        var bytes = new Uint8Array(stride + span * 4);
        bytes.fill(123);
        gl.pixelStorei(gl.PACK_ALIGNMENT, 8);
        gl.readPixels((w - span) >> 1, Math.floor(h * 0.23), span, 2, gl.RGBA, gl.UNSIGNED_BYTE, bytes);
        gl.pixelStorei(gl.PACK_ALIGNMENT, 4);
        var centerOffset = (span >> 1) * 4;
        var fromBytes = function (offset) { return Array.prototype.slice.call(bytes, offset, offset + 4); };
        result.paddedRead = {
            width: span, stride: stride, first: fromBytes(centerOffset), second: fromBytes(stride + centerOffset),
            padding: fromBytes(span * 4)
        };
        result.paddedRead.left = fromBytes(0);
        result.readbackGLError = gl.getError();
        if (result.readbackGLError !== gl.NO_ERROR) throw new Error('GL error during setup/readback');
        if (result.paddedRead.first.join() !== red || result.paddedRead.second.join() !== red ||
            result.paddedRead.padding.join() !== '123,123,123,123')
            throw new Error('Wide padded readback differs');

        var clipped = new Uint8Array(16);
        clipped.fill(123);
        gl.readPixels(-1, 0, 2, 1, gl.RGBA, gl.UNSIGNED_BYTE, clipped.subarray(4, 12));
        result.clippedRead = Array.prototype.slice.call(clipped);
        if (gl.getError() !== gl.NO_ERROR ||
            result.clippedRead.join() !== '123,123,123,123,123,123,123,123,0,0,255,255,123,123,123,123')
            throw new Error('Clipped readback changed skipped pixels or view guards');

        if (attachment !== 'none') {
            result.stage = 'attachment framebuffer';
            var tex = gl.createTexture();
            gl.bindTexture(gl.TEXTURE_2D, tex);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
            gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
            gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, 32, 32, 0, gl.RGBA, gl.UNSIGNED_BYTE, null);
            var fb = gl.createFramebuffer();
            gl.bindFramebuffer(gl.FRAMEBUFFER, fb);
            gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, tex, 0);
            if (attachment === 'depth') {
                var depth = gl.createRenderbuffer();
                gl.bindRenderbuffer(gl.RENDERBUFFER, depth);
                gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT16, 32, 32);
                gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth);
            }
            result.framebufferStatus = gl.checkFramebufferStatus(gl.FRAMEBUFFER);
            if (result.framebufferStatus !== gl.FRAMEBUFFER_COMPLETE) throw new Error('Attachment framebuffer incomplete');
            gl.viewport(0, 0, 32, 32);
            if (attachment === 'depth') {
                gl.enable(gl.DEPTH_TEST);
                gl.clear(gl.DEPTH_BUFFER_BIT);
            }
            draw(0);
            if (attachment === 'depth') {
                // Draw a farther green triangle later. A working depth attachment must keep the red triangle.
                gl.uniform1f(z, 0.5);
                gl.uniform4f(color, 0, 1, 0, 1);
                gl.drawArrays(gl.TRIANGLES, 0, 3);
                gl.uniform1f(z, 0);
                gl.uniform4f(color, 1, 0, 0, 1);
                gl.disable(gl.DEPTH_TEST);
            }
            result.attachmentPixel = pixel(16, 16);
            gl.bindFramebuffer(gl.FRAMEBUFFER, null);
            gl.viewport(0, 0, w, h);
            var sample = gl.createProgram();
            gl.attachShader(sample, shader(gl.VERTEX_SHADER,
                'attribute vec2 point; void main(){gl_Position=vec4(point,0.0,1.0);}'));
            gl.attachShader(sample, shader(gl.FRAGMENT_SHADER,
                'precision mediump float; uniform sampler2D src; void main(){gl_FragColor=texture2D(src,vec2(0.5));}'));
            gl.bindAttribLocation(sample, point, 'point');
            gl.linkProgram(sample);
            if (!gl.getProgramParameter(sample, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(sample));
            gl.useProgram(sample);
            gl.clear(gl.COLOR_BUFFER_BIT);
            gl.drawArrays(gl.TRIANGLES, 0, 3);
            result.sampledPixel = pixel(w >> 1, h >> 1);
            result.attachmentGLError = gl.getError();
            if (result.attachmentGLError !== gl.NO_ERROR || result.attachmentPixel.join() !== red ||
                result.sampledPixel.join() !== red) throw new Error('Attachment or texture sample differs');
            gl.useProgram(program);
        }
        result.stage = 'rAF cadence';
        status.textContent = 'Readback passed. Keep this tab in front while sampling…';
        var frames = 0;
        var previous = null;
        var intervals = [];
        function tick(timestamp) {
            if (done) return;
            try {
                draw(Math.sin(frames / 10) * 0.15);
                frames += 1;
                if (frames > result.warmupFrames) {
                    if (previous !== null) intervals.push(timestamp - previous);
                    previous = timestamp;
                }
                if (intervals.length < result.measuredIntervals) {
                    requestAnimationFrame(tick);
                    return;
                }
                var ordered = intervals.slice().sort(function (a, b) { return a - b; });
                var average = intervals.reduce(function (a, b) { return a + b; }, 0) / intervals.length;
                result.cadence = {
                    averageMs: average, callbacksPerSecond: average > 0 ? 1000 / average : null,
                    medianMs: (ordered[59] + ordered[60]) / 2, p95Ms: ordered[113],
                    maxMs: ordered[119], above25Ms: ordered.filter(function (x) { return x > 25; }).length,
                    nonPositiveIntervals: ordered.filter(function (x) { return x <= 0; }).length
                };
                result.finalGLError = gl.getError();
                if (result.finalGLError !== gl.NO_ERROR) throw new Error('GL error after cadence run');
                if (result.cadence.nonPositiveIntervals) throw new Error('rAF timestamps did not advance');
                result.stage = 'complete';
                finish();
            } catch (error) { finish(error); }
        }
        requestAnimationFrame(tick);
    } catch (error) { finish(error); }
}());
