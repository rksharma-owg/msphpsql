<?php
$server = getenv('MSSQL_SERVER');
$pdo = new PDO("sqlsrv:Server=$server;Database=master;Encrypt=no", '', '', [
    PDO::ATTR_ERRMODE => PDO::ERRMODE_EXCEPTION,
]);
$options = [
    PDO::ATTR_CURSOR => PDO::CURSOR_SCROLL,
    PDO::SQLSRV_ATTR_CURSOR_SCROLL_TYPE => PDO::SQLSRV_CURSOR_BUFFERED,
];
foreach ([false, true] as $emulated) {
    $pdo->setAttribute(PDO::ATTR_EMULATE_PREPARES, $emulated);
    foreach ([$options, array_reverse($options, true)] as $order) {
        $stmt = $pdo->prepare('SELECT 1', $order);
        $stmt->execute();
        $constant = PDO::SQLSRV_CURSOR_BUFFERED;
        $attribute = $stmt->getAttribute(PDO::SQLSRV_ATTR_CURSOR_SCROLL_TYPE);
        $rowCount = $stmt->rowCount();
        $row = $stmt->fetch(PDO::FETCH_NUM, PDO::FETCH_ORI_FIRST);
        echo json_encode([
            'emulated' => $emulated,
            'cursorFirst' => array_key_first($order) === PDO::ATTR_CURSOR,
            'bufferedConstant' => $constant,
            'reportedAttribute' => $attribute,
            'rowCount' => $rowCount,
            'row' => $row,
        ], JSON_THROW_ON_ERROR), PHP_EOL;
        if (($attribute & 0xffffffff) !== ($constant & 0xffffffff) || $rowCount !== 1 || $row !== ['1']) {
            throw new RuntimeException('Unexpected cursor behavior beyond the signed attribute representation');
        }
        $stmt->closeCursor();
    }
}
