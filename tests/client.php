<?php
require __DIR__ . '/../php/src/Client.php';
$dir = sys_get_temp_dir() . '/kopair-' . bin2hex(random_bytes(8));
mkdir($dir, 0700);
$kp = new Kopair\Client(getenv('TEST_KEY'), getenv('TEST_URL'), cacheDirectory: $dir);
if (!$kp->ready()) exit(1);
$next = new Kopair\Client(getenv('TEST_KEY'), getenv('TEST_URL'), cacheDirectory: $dir);
if (!$next->ready()) exit(1);
$local = fn($id, $c = ['country'=>'DE']) => $kp->getVariant('checkout',$id,'/pay',null,$c);
for ($i=0; $i<100; ++$i) {
    $decision = $local('user_123');
    if ($decision['variant'] !== 'B' || !str_contains($decision['decision_id'],'de65f47a-0c5c-974f-d0e1-70029a2cfced'))
        throw new RuntimeException('wrong local assignment');
}
if ($local('a', ['language'=>'ru','viewport'=>'mobile'])['variant'] !== 'A' ||
    $local('c')['variant'] !== null || $local('a',[])['variant'] !== null) exit(1);
if ($local('a')['variant'] !== 'A') exit(1);
$kp->identify('a', 'user_123');
if ($next->getVariant('checkout','a','/pay',null,['country'=>'DE'])['variant'] !== 'A') exit(1);
if ($local('a',[])['variant'] !== null) exit(1);
$kp->refreshLocal();
foreach ([503=>'A',403=>null] as $status=>$expected) {
    try { $kp->refreshLocal($dir); exit(1); }
    catch (RuntimeException $e) { if ($e->getCode() !== $status) throw $e; }
    if ($local('a')['variant'] !== $expected) exit(1);
}
foreach (glob($dir . '/*.json*') as $path) unlink($path);
$kp = new Kopair\Client(getenv('TEST_KEY'), getenv('TEST_URL'), cacheDirectory: $dir, refreshInterval: 0);
$read = fn() => $kp->getVariant('checkout','a','/pay',context:['country'=>'DE']);
if ($read()['variant'] !== 'A' || $read()['variant'] !== 'A') exit(1);
foreach (glob($dir . '/*.json*') as $path) unlink($path);
rmdir($dir);
$web = $kp->getVariantRemote('checkout', 'visitor', '/checkout');
if ($web['variant'] !== 'A' || $web['visual_changes'] !== true) exit(1);
$d = $kp->getVariantRemote('signup', 'visitor', '/start', 'B', ['language' => 'en']);
if ($d['variant'] !== 'B' || $kp->exposure($d['decision_id'])['accepted'] !== 2 ||
    $kp->track('visitor', 'purchase', 'signup')['accepted'] !== 1 ||
    $kp->getVariantRemote('signup', 'other', '/start')['variant'] !== null) exit(1);
if ($kp->identify('visitor','anon')['accepted'] !== 1 ||
    $kp->track('visitor','signup',sessionId:'s1',eventId:'e1',anonymousId:'anon')['conversions'] !== 0) exit(1);
try {
    $kp->identify('other', 'anon');
    exit(1);
} catch (RuntimeException $e) {
    if ($e->getCode() !== 409) throw $e;
}
if ($kp->track('user_123', 'purchase')['accepted'] !== 1) exit(1);
