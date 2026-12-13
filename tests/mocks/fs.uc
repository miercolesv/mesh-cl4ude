const values = {
    '/proc/sys/kernel/random/boot_id':'00000000-0000-4000-8000-000000000001',
    '/sys/class/net/wan/carrier':'1',
    '/sys/class/net/wan/speed':'2500',
    '/sys/class/net/wan/duplex':'full',
    '/sys/class/net/lan1/carrier':'0',
    '/sys/class/net/lan1/speed':'-1'
};
return {
    stdout: { write: function(s) { print(s); return length(s); }, flush: () => true },
    lsdir: (path) => ['lan1','wan','lo','br-lan','phy1-ap0'],
    readlink: (path) => index(path,'phy1-ap0') >= 0 ? 'phy1' : 'phy0',
    basename: (path) => path,
    readfile: (path) => values[path]
};
