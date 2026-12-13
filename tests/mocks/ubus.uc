return { connect: () => ({
    list: () => ['system','hostapd','hostapd.phy0-ap0','hostapd.phy1-ap0','network'],
    call: (obj, method) => {
        if (obj == 'system' && method == 'board')
            return {board_name:'cudy,m3000-v2-yt8821',release:{version:'25.12.6'}, serial:'PRIVATE'};
        if (method == 'get_status')
            return { bssid:obj == 'hostapd.phy0-ap0' ? '02:00:00:00:00:AA' : '02:00:00:00:00:BB',
                ssid:'Lab A', freq:obj == 'hostapd.phy0-ap0' ? 2412 : 5180,
                channel:obj == 'hostapd.phy0-ap0' ? 1 : 36, status:'ENABLED' };
        if (method == 'get_clients' && obj == 'hostapd.phy1-ap0')
            return {freq:5180,clients:{
                '02:00:00:00:01:0C':{assoc:true,authorized:true,signal:4294967231,
                    rate:{tx:72060000,rx:60050000},bytes:{tx:1024,rx:512},signature:'PRIVATE'},
                '02:00:00:00:01:0d':{assoc:false}
            }};
        if (method == 'get_clients') return null;
        die('Unexpected method');
    }
}) };
