return {
    const: { NL80211_CMD_GET_SURVEY:50, NLM_F_DUMP:768 },
    request: (cmd, flags, attrs) => {
        if (cmd != 50 || flags != 768 || attrs.dev != 'phy1-ap0') return null;
        return [{survey_info:{frequency:5200,time:100,busy:32}},
                {survey_info:{frequency:5180,time:1000,busy:310,noise:-95}}];
    }
};
