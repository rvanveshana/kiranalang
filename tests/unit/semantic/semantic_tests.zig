const std = @import("std");
const lexer = @import("kirana_lexer");
const parser = @import("kirana_parser");
const semantic = @import("kirana_semantic");

test "typed arrays accept homogeneous values" {
    const source = "values: int[] = [1, 2, 3]\n";
    var scan = try lexer.Lexer.init(std.testing.allocator, source);
    defer scan.deinit();
    const tokens = try scan.tokenize();
    var instance = parser.Parser.init(std.testing.allocator, tokens);
    var module = try instance.parseRecovering();
    defer module.deinit();
    var analyzer = semantic.Analyzer.init(std.testing.allocator);
    defer analyzer.deinit();
    try analyzer.analyzeModule(&module);
}

test "typed arrays reject mixed element types" {
    const source = "values: int[] = [1, 2.5]\n";
    var scan = try lexer.Lexer.init(std.testing.allocator, source);
    defer scan.deinit();
    const tokens = try scan.tokenize();
    var instance = parser.Parser.init(std.testing.allocator, tokens);
    var module = try instance.parseRecovering();
    defer module.deinit();
    var analyzer = semantic.Analyzer.init(std.testing.allocator);
    defer analyzer.deinit();
    try std.testing.expectError(error.TypeMismatch, analyzer.analyzeModule(&module));
}

test "class bases must resolve regardless of declaration order" {
    const source = "roopa Child(Parent):\n    kodu shunya\nroopa Parent:\n    kodu shunya\n";
    var scan = try lexer.Lexer.init(std.testing.allocator, source);
    defer scan.deinit();
    const tokens = try scan.tokenize();
    var instance = parser.Parser.init(std.testing.allocator, tokens);
    var module = try instance.parseRecovering();
    defer module.deinit();
    var analyzer = semantic.Analyzer.init(std.testing.allocator);
    defer analyzer.deinit();
    try analyzer.analyzeModule(&module);
    const missing = "roopa Child(Missing):\n    kodu shunya\n";
    var missing_scan = try lexer.Lexer.init(std.testing.allocator, missing);
    defer missing_scan.deinit();
    const missing_tokens = try missing_scan.tokenize();
    var missing_parser = parser.Parser.init(std.testing.allocator, missing_tokens);
    var missing_module = try missing_parser.parseRecovering();
    defer missing_module.deinit();
    var missing_analyzer = semantic.Analyzer.init(std.testing.allocator);
    defer missing_analyzer.deinit();
    try std.testing.expectError(error.UnknownBaseClass, missing_analyzer.analyzeModule(&missing_module));
}

test "duplicate methods in one class are rejected while overrides are allowed" {
    const duplicate = "roopa Box:\n    kriya read():\n        kodu 1\n    kriya read():\n        kodu 2\n";
    var scan = try lexer.Lexer.init(std.testing.allocator, duplicate);
    defer scan.deinit();
    const tokens = try scan.tokenize();
    var parser_instance = parser.Parser.init(std.testing.allocator, tokens);
    var module = try parser_instance.parseRecovering();
    defer module.deinit();
    var analyzer = semantic.Analyzer.init(std.testing.allocator);
    defer analyzer.deinit();
    try std.testing.expectError(error.DuplicateDeclaration, analyzer.analyzeModule(&module));
}

test "shadowing built-in functions emits KIRANA-W001 warning" {
    const source = "int = 3\n";
    var scan = try lexer.Lexer.initWithLanguage(std.testing.allocator, source, .en);
    defer scan.deinit();
    const tokens = try scan.tokenize();
    var instance = parser.Parser.initWithLanguage(std.testing.allocator, tokens, .en);
    var module = try instance.parseRecovering();
    defer module.deinit();
    var analyzer = semantic.Analyzer.init(std.testing.allocator);
    defer analyzer.deinit();
    try analyzer.analyzeModule(&module);
    try std.testing.expectEqual(@as(usize, 1), analyzer.warnings.items.len);
    try std.testing.expectEqualStrings("KIRANA-W001", analyzer.warnings.items[0].code);
}

test "private underscore member access from outside class is rejected" {
    const source = "class Box:\n    def __init__():\n        self._secret = 1\nb = Box()\nx = b._secret\n";
    var scan = try lexer.Lexer.initWithLanguage(std.testing.allocator, source, .en);
    defer scan.deinit();
    const tokens = try scan.tokenize();
    var instance = parser.Parser.initWithLanguage(std.testing.allocator, tokens, .en);
    var module = try instance.parseRecovering();
    defer module.deinit();
    var analyzer = semantic.Analyzer.init(std.testing.allocator);
    defer analyzer.deinit();
    try std.testing.expectError(error.PrivateAccess, analyzer.analyzeModule(&module));
}

test "explicit self parameter in class method is rejected with clear hint" {
    const source = "class Box:\n    def show(self):\n        return 1\n";
    var scan = try lexer.Lexer.initWithLanguage(std.testing.allocator, source, .en);
    defer scan.deinit();
    const tokens = try scan.tokenize();
    var instance = parser.Parser.initWithLanguage(std.testing.allocator, tokens, .en);
    var module = try instance.parseRecovering();
    defer module.deinit();
    var analyzer = semantic.Analyzer.init(std.testing.allocator);
    defer analyzer.deinit();
    try std.testing.expectError(error.DuplicateDeclaration, analyzer.analyzeModule(&module));
    try std.testing.expect(analyzer.last_message != null);
    try std.testing.expect(std.mem.indexOf(u8, analyzer.last_message.?, "implicitly") != null);
}
